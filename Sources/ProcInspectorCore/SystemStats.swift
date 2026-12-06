import Foundation
import CProcInspector

/// IOKit GPU statistics snapshot.
public struct GPUStats: Sendable {
    public var utilization: Double       // aggregate %
    public var vramBytes: UInt64         // aggregate
    /// pid -> (util %, vram bytes)
    public var perProcess: [pid_t: (util: Double, vram: UInt64)]

    public static let empty = GPUStats(utilization: 0, vramBytes: 0, perProcess: [:])

    public static func sample() -> GPUStats {
        var s = cp_gpu_stats_t()
        guard cp_gpu_stats(&s) == 0 else { return .empty }
        defer { cp_gpu_stats_free(&s) }
        var per: [pid_t: (Double, UInt64)] = [:]
        for i in 0..<Int(s.count) {
            let pid = s.pids[i]
            per[pid] = (s.utils[i], s.vrams[i])
        }
        return GPUStats(utilization: s.gpu_utilization, vramBytes: s.vram_bytes, perProcess: per)
    }
}

/// Per-pid network byte counters (NetworkStatistics framework, optional).
public struct NetCounters: Sendable {
    /// pid -> cumulative (rx, tx) bytes
    public var counters: [pid_t: (rx: UInt64, tx: UInt64)]

    public static let unavailable = NetCounters(counters: [:])
    public static var isAvailable: Bool { cp_nstat_available() != 0 }

    public static func snapshot() -> NetCounters? {
        var pids: UnsafeMutablePointer<pid_t>?
        var rx: UnsafeMutablePointer<UInt64>?
        var tx: UnsafeMutablePointer<UInt64>?
        var count: UInt32 = 0
        guard cp_nstat_snapshot(&pids, &rx, &tx, &count) == 0,
              let p = pids, let r = rx, let t = tx else { return nil }
        defer {
            cp_free(p); cp_free(r); cp_free(t)
        }
        var dict: [pid_t: (UInt64, UInt64)] = [:]
        dict.reserveCapacity(Int(count))
        for i in 0..<Int(count) {
            dict[p[i]] = (r[i], t[i])
        }
        return NetCounters(counters: dict)
    }
}
