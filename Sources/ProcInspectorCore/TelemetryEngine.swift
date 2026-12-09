import Foundation
import CProcInspector
#if canImport(Darwin)
import Darwin
#endif

/// Samples all processes on a configurable interval and maintains
/// per-pid ring buffers of MetricSamples.
public actor TelemetryEngine {

    public enum Interval: Sendable, CaseIterable {
        case halfSecond, oneSecond, twoSeconds, fiveSeconds, paused

        public var seconds: Double {
            switch self {
            case .halfSecond: return 0.5
            case .oneSecond: return 1.0
            case .twoSeconds: return 2.0
            case .fiveSeconds: return 5.0
            case .paused: return 0
            }
        }
        public var label: String {
            switch self {
            case .halfSecond: return "0.5s"
            case .oneSecond: return "1.0s"
            case .twoSeconds: return "2.0s"
            case .fiveSeconds: return "5.0s"
            case .paused: return "Paused"
            }
        }
    }

    public static let historyCapacity = 120

    private var interval: Interval = .oneSecond
    private var records: [pid_t: ProcessRecord] = [:]
    private var knownPids: Set<pid_t> = []
    private var prevCpu: [pid_t: (user: UInt64, system: UInt64)] = [:]
    private var prevDisk: [pid_t: (read: UInt64, write: UInt64)] = [:]
    private var prevNet: [pid_t: (rx: UInt64, tx: UInt64)] = [:]
    private var prevWakeups: [pid_t: UInt64] = [:]
    private var prevCsw: [pid_t: UInt64] = [:]
    private var prevEnergy: [pid_t: UInt64] = [:]
    private var prevNetCounters: [pid_t: (rx: UInt64, tx: UInt64)] = [:]
    private var prevNetTime: Date?
    private var lastNetRates: [pid_t: (rx: Double, tx: Double)] = [:]
    private var netTick = 0
    private var prevGlobalDisk: (read: UInt64, write: UInt64) = (0, 0)
    private var prevGlobalNet: (rx: UInt64, tx: UInt64) = (0, 0)
    private var prevGlobalTime: Date?
    private var timebaseNumer: UInt32 = 1
    private var timebaseDenom: UInt32 = 1
    private var samplingTask: Task<Void, Never>?
    private var state = TelemetryState()
    private var newUntil: [pid_t: Date] = [:]
    private var termUntil: [pid_t: Date] = [:]
    private var globalHistory = CircularBuffer<GlobalSample>(capacity: TelemetryEngine.historyCapacity)
    private var signingCache = CodeSigning.SigningCache.shared

    public init() {
        var n: UInt32 = 1, d: UInt32 = 1
        cp_timebase(&n, &d)
        timebaseNumer = n; timebaseDenom = d
        state.isElevated = cp_is_root() != 0
    }

    // MARK: - Control

    public func setInterval(_ i: Interval) {
        interval = i
        restartLoop()
    }

    public func currentInterval() -> Interval { interval }

    public func latest() -> TelemetryState {
        var s = state
        let now = Date()
        // refresh transient flags
        for (pid, rec) in records {
            var r = rec
            r.isNew = (newUntil[pid] ?? .distantPast) > now
            r.isTerminated = (termUntil[pid] ?? .distantPast) > now
            s.processes[pid] = r
        }
        s.timestamp = now
        s.isElevated = cp_is_root() != 0
        return s
    }

    public func record(for pid: pid_t) -> ProcessRecord? { records[pid] }

    /// Lazily populate code-signing info for up to `limit` processes per call.
    /// Called periodically by the UI so the Security framework isn't hammered.
    public func fillSigning(limit: Int = 40) async {
        var n = 0
        // prioritize user processes, then by pid for determinism
        let candidates = records.values
            .filter { $0.signing == nil }
            .sorted { ($0.info.uid == 0 ? 1 : 0, $0.info.pid) < ($1.info.uid == 0 ? 1 : 0, $1.info.pid) }
        for rec in candidates {
            if n >= limit { break }
            let pid = rec.info.pid
            guard var cur = records[pid], cur.signing == nil else { continue }
            cur.signing = await signingCache.info(forPid: pid)
            records[pid] = cur
            n += 1
        }
    }

    /// Force a single sample (used by tests / manual refresh).
    @discardableResult
    public func sampleOnce() -> TelemetryState {
        tick()
        return latest()
    }

    public func start() { restartLoop() }
    public func stop() {
        samplingTask?.cancel()
        samplingTask = nil
    }

    private func restartLoop() {
        samplingTask?.cancel()
        samplingTask = nil
        guard interval != .paused else { return }
        let secs = interval.seconds
        samplingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.tick()
                try? await Task.sleep(nanoseconds: UInt64(secs * 1_000_000_000))
            }
        }
    }

    // MARK: - Sampling

    private func tick() {
        let now = Date()
        let pids = ProcInfo.allPids()
        let currentSet = Set(pids)

        // detect spawned / terminated
        for pid in currentSet.subtracting(knownPids) {
            newUntil[pid] = now.addingTimeInterval(2)
        }
        for pid in knownPids.subtracting(currentSet) {
            termUntil[pid] = now.addingTimeInterval(2)
        }
        // purge old terminated highlight markers occasionally
        if termUntil.count > 4096 {
            termUntil = termUntil.filter { $0.value > now }
        }

        // GPU stats (IOKit)
        let gpu = GPUStats.sample()

        // Network counters via NetworkStatistics — expensive full-system snapshot,
        // so refresh every 4th tick and reuse the last computed rates between snapshots.
        netTick += 1
        let doNetSnapshot = (netTick % 4 == 1)
        let netSnap = doNetSnapshot ? NetCounters.snapshot() : nil
        var netDelta: (perPid: [pid_t: (rx: Double, tx: Double)], totalRx: Double, totalTx: Double, dt: Double)? = nil
        if let snap = netSnap {
            let prev = prevNetCounters
            // First snapshot only establishes the baseline — counters are
            // cumulative since process start, so deltas would be bogus.
            if let t0 = prevNetTime {
                let dt = now.timeIntervalSince(t0)
                var per: [pid_t: (Double, Double)] = [:]
                var totRx = 0.0, totTx = 0.0
                for (pid, cur) in snap.counters {
                    let p = prev[pid] ?? (0, 0)
                    let drx = Double(cur.rx > p.rx ? cur.rx - p.rx : 0)
                    let dtx = Double(cur.tx > p.tx ? cur.tx - p.tx : 0)
                    per[pid] = (drx / dt, dtx / dt)
                    totRx += drx; totTx += dtx
                }
                lastNetRates = per
                netDelta = (per, totRx / dt, totTx / dt, dt)
            }
            prevNetCounters = snap.counters
            prevNetTime = now
        } else if !lastNetRates.isEmpty {
            // reuse last rates; totals approximated from per-pid sums
            var totRx = 0.0, totTx = 0.0
            for (_, r) in lastNetRates { totRx += r.0; totTx += r.1 }
            netDelta = (lastNetRates, totRx, totTx, 1)
        }

        // Global memory
        let mem = GlobalMemory.sample()

        // Global CPU via host_processor_info
        let hostCPU = HostCPU.sample()

        // Global disk delta = sum of per-process deltas
        var sumDiskRead = 0.0, sumDiskWrite = 0.0
        var sumNetRx = 0.0, sumNetTx = 0.0
        var sumPowerW = 0.0

        for pid in pids {
            guard let info = makeInfo(pid: pid) else { continue }
            var rec = records[pid] ?? ProcessRecord(info: info)
            rec.info = info // refresh ppid/name in case of reuse

            var sample = MetricSample(timestamp: now)

            // CPU
            if let cpu = ProcInfo.cpuTimeTicks(pid) {
                if let prev = prevCpu[pid] {
                    let dUser = doubleDelta(cpu.user, prev.user)
                    let dSys = doubleDelta(cpu.system, prev.system)
                    let dt = max(now.timeIntervalSince(state.timestamp), 0.001)
                    // mach ticks -> seconds
                    let secs = machSeconds(dUser + dSys)
                    let wall = dt
                    sample.cpuUser = machSeconds(dUser) / wall * 100.0
                    sample.cpuSystem = machSeconds(dSys) / wall * 100.0
                    sample.cpuTotal = sample.cpuUser + sample.cpuSystem
                    _ = secs
                }
                // cumulative CPU time (user+system) in seconds
                sample.cpuTimeSeconds = machSeconds(cpu.user) + machSeconds(cpu.system)
                sample.cpuTimeKnown = true
                prevCpu[pid] = cpu
            }

            // Memory
            if let ru = ProcInfo.rusage(pid) {
                sample.footprint = ru.ri_phys_footprint
                sample.rss = ru.ri_resident_size
                sample.diskReadBps = 0 // filled below
                let dRead = Double(ru.ri_diskio_bytesread)
                let dWrite = Double(ru.ri_diskio_byteswritten)
                let dt = max(now.timeIntervalSince(state.timestamp), 0.001)
                if let prev = prevDisk[pid] {
                    let dr = dRead >= Double(prev.read) ? dRead - Double(prev.read) : 0
                    let dw = dWrite >= Double(prev.write) ? dWrite - Double(prev.write) : 0
                    sample.diskReadBps = dr / dt
                    sample.diskWriteBps = dw / dt
                    sumDiskRead += sample.diskReadBps
                    sumDiskWrite += sample.diskWriteBps
                }
                prevDisk[pid] = (UInt64(dRead), UInt64(dWrite))
                sample.idleWakeupsPerSec = 0
                if let prevW = prevWakeups[pid], ru.ri_pkg_idle_wkups >= prevW {
                    let dt = max(now.timeIntervalSince(state.timestamp), 0.001)
                    sample.idleWakeupsPerSec = Double(ru.ri_pkg_idle_wkups - prevW) / dt
                }
                prevWakeups[pid] = ru.ri_pkg_idle_wkups
                // Billed energy (nanojoules, cumulative) → watts
                if let prevE = prevEnergy[pid], ru.ri_billed_energy >= prevE {
                    let dNJ = ru.ri_billed_energy - prevE
                    let dt = max(now.timeIntervalSince(state.timestamp), 0.001)
                    sample.powerW = Double(dNJ) / dt / 1e9
                    sumPowerW += sample.powerW
                }
                prevEnergy[pid] = ru.ri_billed_energy
                sample.socketCount = 0
            }
            if let vt = ProcInfo.virtualSize(pid) { sample.virtualSize = vt }
            if let fl = ProcInfo.faults(pid) { sample.pageFaults = fl }
            if let ti = ProcInfo.taskInfo(pid) {
                if let prev = prevCsw[pid] {
                    let dt = max(now.timeIntervalSince(state.timestamp), 0.001)
                    let cur = UInt64(ti.pti_csw)
                    if cur >= prev {
                        sample.contextSwitchesPerSec = Double(cur - prev) / dt
                    }
                }
                prevCsw[pid] = UInt64(ti.pti_csw)
            }

            // GPU
            if let g = gpu.perProcess[pid] {
                sample.gpuUtil = g.util
                sample.gpuVram = g.vram
            }

            // Network
            if let nd = netDelta {
                if let n = nd.perPid[pid] {
                    sample.netRxBps = n.rx
                    sample.netTxBps = n.tx
                }
                sumNetRx += sample.netRxBps
                sumNetTx += sample.netTxBps
            }
            sample.socketCount = ProcInfo.socketCount(pid)

            rec.history.push(sample)
            rec.latest = sample
            records[pid] = rec
        }

        // Drop records for dead pids (keep briefly for terminated highlight)
        let dead = records.keys.filter { !currentSet.contains($0) }
        for pid in dead {
            if let term = termUntil[pid], term > now {
                // keep record so UI can flash it
            } else {
                records.removeValue(forKey: pid)
                prevCpu.removeValue(forKey: pid)
                prevDisk.removeValue(forKey: pid)
                prevWakeups.removeValue(forKey: pid)
                prevCsw.removeValue(forKey: pid)
                prevEnergy.removeValue(forKey: pid)
            }
        }
        // bound terminated records
        if records.count > 8192 {
            for pid in records.keys where !currentSet.contains(pid) {
                records.removeValue(forKey: pid)
            }
        }

        knownPids = currentSet

        // Assemble global state
        var s = TelemetryState()
        s.processes = records.mapValues { rec in
            var r = rec
            r.isNew = (newUntil[rec.info.pid] ?? .distantPast) > now
            r.isTerminated = (termUntil[rec.info.pid] ?? .distantPast) > now
            return r
        }
        s.globalCPUUser = hostCPU.user
        s.globalCPUSystem = hostCPU.system
        s.globalCPU = hostCPU.user + hostCPU.system
        s.memoryUsed = mem.used
        s.memoryTotal = mem.total
        s.memoryPressure = mem.pressure
        s.diskReadBps = sumDiskRead
        s.diskWriteBps = sumDiskWrite
        s.netRxBps = netDelta?.totalRx ?? sumNetRx
        s.netTxBps = netDelta?.totalTx ?? sumNetTx
        s.gpuUtil = gpu.utilization
        s.gpuVram = gpu.vramBytes
        s.powerW = sumPowerW
        s.isElevated = cp_is_root() != 0
        var g = GlobalSample(timestamp: now)
        g.cpuUser = s.globalCPUUser; g.cpuSystem = s.globalCPUSystem
        g.memUsed = s.memoryUsed; g.memTotal = s.memoryTotal
        g.diskReadBps = s.diskReadBps; g.diskWriteBps = s.diskWriteBps
        g.netRxBps = s.netRxBps; g.netTxBps = s.netTxBps
        g.gpuUtil = s.gpuUtil
        g.gpuVram = s.gpuVram
        g.powerW = s.powerW
        globalHistory.push(g)
        s.globalHistory = globalHistory.elements
        state = s
        prevGlobalTime = now
    }

    private func makeInfo(pid: pid_t) -> ProcessInfo? {
        guard let bi = ProcInfo.bsdInfo(pid) else { return nil }
        let path = ProcInfo.path(pid)
        let start = bi.startSec > 0 ? Date(timeIntervalSince1970: TimeInterval(bi.startSec) + TimeInterval(bi.startUsec) / 1_000_000) : nil
        return ProcessInfo(pid: pid, ppid: bi.ppid, name: bi.name.isEmpty ? path.split(separator: "/").last.map(String.init) ?? "pid \(pid)" : bi.name,
                           path: path, uid: bi.uid, gid: bi.gid, startTime: start)
    }

    private func machSeconds(_ ticks: UInt64) -> Double {
        Double(ticks) * Double(timebaseNumer) / Double(timebaseDenom) / 1_000_000_000.0
    }

    private func doubleDelta(_ cur: UInt64, _ prev: UInt64) -> UInt64 {
        cur >= prev ? cur - prev : 0
    }
}

// MARK: - Global memory

struct GlobalMemory {
    var used: UInt64 = 0
    var total: UInt64 = 0
    var pressure: Double = 0 // 0...1

    static func sample() -> GlobalMemory {
        var m = GlobalMemory()
        var size = MemoryLayout<UInt64>.size
        var val: UInt64 = 0
        sysctlbyname("hw.memsize", &val, &size, nil, 0)
        m.total = val
        // memory pressure level (percentage of limit in use)
        var level: Int32 = 0
        var lsize = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_level", &level, &lsize, nil, 0) == 0 {
            m.pressure = min(1.0, max(0.0, Double(level) / 100.0))
        }
        // host_statistics64 for used estimate
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { ibr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, ibr, &count)
            }
        }
        if kr == KERN_SUCCESS {
            var pageSize = vm_size_t(0)
            host_page_size(mach_host_self(), &pageSize)
            let ps = UInt64(pageSize)
            let free = UInt64(stats.free_count) * ps
            let inactive = UInt64(stats.inactive_count) * ps
            let purgeable = UInt64(stats.purgeable_count) * ps
            let speculative = UInt64(stats.speculative_count) * ps
            let available = free + inactive + purgeable + speculative
            m.used = m.total > available ? m.total - available : 0
        }
        return m
    }
}

// MARK: - Host CPU

struct HostCPU {
    var user: Double = 0
    var system: Double = 0

    /// Aggregate CPU via host_statistics(HOST_CPU_LOAD_INFO) tick deltas.
    static func sample() -> HostCPU {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { ib in
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, ib, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return HostCPU() }
        // cpu_ticks[CPU_STATE_*]: USER=0, SYSTEM=1, IDLE=2, NICE=3
        let t = info.cpu_ticks
        let userTicks = Double(t.0) + Double(t.3) // user + nice
        let sysTicks = Double(t.1)
        let totalTicks = userTicks + sysTicks + Double(t.2)
        return HostCPUDelta.compute(userTicks: userTicks, sysTicks: sysTicks, totalTicks: totalTicks)
    }
}

/// Delta-based global CPU to get percentages.
final class HostCPUDelta {
    private nonisolated(unsafe) static var prev: (user: Double, sys: Double, total: Double, time: Date)?
    private static let lock = NSLock()

    static func compute(userTicks: Double, sysTicks: Double, totalTicks: Double) -> HostCPU {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        guard let p = prev else {
            prev = (userTicks, sysTicks, totalTicks, now)
            return HostCPU()
        }
        let dt = max(now.timeIntervalSince(p.time), 0.001)
        let dTotal = max(totalTicks - p.total, 1)
        var h = HostCPU()
        h.user = max(0, (userTicks - p.user) / dTotal * 100.0)
        h.system = max(0, (sysTicks - p.sys) / dTotal * 100.0)
        prev = (userTicks, sysTicks, totalTicks, now)
        _ = dt
        return h
    }
}
