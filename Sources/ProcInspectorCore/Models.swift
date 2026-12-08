import Foundation
import CProcInspector

/// One telemetry sample for a process (rates computed by the engine).
public struct MetricSample: Sendable, Equatable {
    public var timestamp: Date
    public var cpuUser: Double      // % of one core
    public var cpuSystem: Double    // % of one core
    public var cpuTotal: Double
    public var footprint: UInt64    // bytes
    public var rss: UInt64
    public var virtualSize: UInt64
    public var pageFaults: UInt64
    public var diskReadBps: Double
    public var diskWriteBps: Double
    public var gpuUtil: Double      // %
    public var gpuVram: UInt64      // bytes
    public var netRxBps: Double
    public var netTxBps: Double
    public var idleWakeupsPerSec: Double
    public var contextSwitchesPerSec: Double
    public var socketCount: Int
    public var powerW: Double        // billed energy rate, watts
    public var cpuTimeSeconds: Double // cumulative user+system CPU time
    public var cpuTimeKnown: Bool    // false when taskinfo was inaccessible (no root)

    public init(timestamp: Date = .now) {
        self.timestamp = timestamp
        self.cpuUser = 0; self.cpuSystem = 0; self.cpuTotal = 0
        self.footprint = 0; self.rss = 0; self.virtualSize = 0; self.pageFaults = 0
        self.diskReadBps = 0; self.diskWriteBps = 0
        self.gpuUtil = 0; self.gpuVram = 0
        self.netRxBps = 0; self.netTxBps = 0
        self.idleWakeupsPerSec = 0; self.contextSwitchesPerSec = 0
        self.socketCount = 0; self.powerW = 0
        self.cpuTimeSeconds = 0
        self.cpuTimeKnown = false
    }
}

/// Static identity info for a process.
public struct ProcessInfo: Sendable, Equatable {
    public var pid: pid_t
    public var ppid: pid_t
    public var name: String
    public var path: String
    public var uid: uid_t
    public var gid: gid_t
    public var startTime: Date?
    public var isSystem: Bool { uid == 0 }

    public init(pid: pid_t, ppid: pid_t, name: String, path: String,
                uid: uid_t, gid: gid_t, startTime: Date?) {
        self.pid = pid; self.ppid = ppid; self.name = name; self.path = path
        self.uid = uid; self.gid = gid; self.startTime = startTime
    }
}

/// Access-denied marker used for SIP-protected processes.
public enum ProtectedValue {
    public static let sip = "<Protected by SIP>"
    public static let accessDenied = "<Access Denied - Run as Root>"
}

public enum SignStatus: String, Sendable {
    case apple = "Apple"
    case signed = "Signed"
    case adhoc = "Ad-hoc"
    case unsigned = "Unsigned"
    case unknown = "Unknown"
}

public struct SigningInfo: @unchecked Sendable {
    public var status: SignStatus
    public var teamID: String?
    public var identifier: String?
    public var entitlements: [String: Any]?

    public var displayName: String {
        switch status {
        case .apple: return "Apple"
        case .signed: return teamID.map { "Signed: \($0)" } ?? "Signed"
        case .adhoc: return "Ad-hoc"
        case .unsigned: return "Unsigned"
        case .unknown: return "Unknown"
        }
    }
}

/// System-wide sample for header sparklines.
public struct GlobalSample: Sendable {
    public var timestamp: Date
    public var cpuUser: Double
    public var cpuSystem: Double
    public var memUsed: UInt64
    public var memTotal: UInt64
    public var diskReadBps: Double
    public var diskWriteBps: Double
    public var netRxBps: Double
    public var netTxBps: Double
    public var gpuUtil: Double
    public var gpuVram: UInt64
    public var powerW: Double

    public init(timestamp: Date = .now) {
        self.timestamp = timestamp
        self.cpuUser = 0; self.cpuSystem = 0
        self.memUsed = 0; self.memTotal = 0
        self.diskReadBps = 0; self.diskWriteBps = 0
        self.netRxBps = 0; self.netTxBps = 0
        self.gpuUtil = 0; self.gpuVram = 0; self.powerW = 0
    }
}

/// Immutable snapshot published each telemetry tick.
public struct TelemetryState: Sendable {
    public var processes: [pid_t: ProcessRecord]
    public var globalCPU: Double
    public var globalCPUUser: Double
    public var globalCPUSystem: Double
    public var memoryUsed: UInt64
    public var memoryTotal: UInt64
    public var memoryPressure: Double // 0...1
    public var diskReadBps: Double
    public var diskWriteBps: Double
    public var netRxBps: Double
    public var netTxBps: Double
    public var gpuUtil: Double
    public var gpuVram: UInt64
    public var powerW: Double
    public var timestamp: Date
    public var isElevated: Bool
    public var globalHistory: [GlobalSample]

    public init() {
        self.processes = [:]
        self.globalCPU = 0; self.globalCPUUser = 0; self.globalCPUSystem = 0
        self.memoryUsed = 0; self.memoryTotal = 0; self.memoryPressure = 0
        self.diskReadBps = 0; self.diskWriteBps = 0
        self.netRxBps = 0; self.netTxBps = 0
        self.gpuUtil = 0; self.gpuVram = 0; self.powerW = 0
        self.timestamp = .now
        self.isElevated = cp_is_root() != 0
        self.globalHistory = []
    }
}

/// Aggregated metric totals across a process and all its descendants.
/// Used for subtree-aware sorting in tree view.
public struct MetricTotals: Sendable {
    public var cpuTotal: Double = 0
    public var footprint: Double = 0
    public var rss: Double = 0
    public var virtualSize: Double = 0
    public var pageFaults: Double = 0
    public var diskReadBps: Double = 0
    public var diskWriteBps: Double = 0
    public var gpuUtil: Double = 0
    public var gpuVram: Double = 0
    public var netRxBps: Double = 0
    public var netTxBps: Double = 0
    public var idleWakeupsPerSec: Double = 0
    public var contextSwitchesPerSec: Double = 0
    public var socketCount: Double = 0
    public var powerW: Double = 0
    public var cpuTimeSeconds: Double = 0
    /// True if any process in the aggregate reported CPU time (i.e. we had
    /// permission to read taskinfo). Used to sort "unknown" last.
    public var cpuTimeKnown: Bool = false

    public init() {}

    public init(sample: MetricSample) {
        self.init()
        add(sample)
    }

    public mutating func add(_ s: MetricSample) {
        cpuTotal += s.cpuTotal
        footprint += Double(s.footprint)
        rss += Double(s.rss)
        virtualSize += Double(s.virtualSize)
        pageFaults += Double(s.pageFaults)
        diskReadBps += s.diskReadBps
        diskWriteBps += s.diskWriteBps
        gpuUtil += s.gpuUtil
        gpuVram += Double(s.gpuVram)
        netRxBps += s.netRxBps
        netTxBps += s.netTxBps
        idleWakeupsPerSec += s.idleWakeupsPerSec
        contextSwitchesPerSec += s.contextSwitchesPerSec
        socketCount += Double(s.socketCount)
        powerW += s.powerW
        cpuTimeSeconds += s.cpuTimeSeconds
        cpuTimeKnown = cpuTimeKnown || s.cpuTimeKnown
    }

    public mutating func add(_ o: MetricTotals) {
        cpuTotal += o.cpuTotal; footprint += o.footprint; rss += o.rss
        virtualSize += o.virtualSize; pageFaults += o.pageFaults
        diskReadBps += o.diskReadBps; diskWriteBps += o.diskWriteBps
        gpuUtil += o.gpuUtil; gpuVram += o.gpuVram
        netRxBps += o.netRxBps; netTxBps += o.netTxBps
        idleWakeupsPerSec += o.idleWakeupsPerSec
        contextSwitchesPerSec += o.contextSwitchesPerSec
        socketCount += o.socketCount
        powerW += o.powerW
        cpuTimeSeconds += o.cpuTimeSeconds
        cpuTimeKnown = cpuTimeKnown || o.cpuTimeKnown
    }
}

/// Live record for one process: identity + metric history.
public struct ProcessRecord: Sendable {
    public var info: ProcessInfo
    public var history: CircularBuffer<MetricSample>
    public var latest: MetricSample?
    public var isNew: Bool
    public var isTerminated: Bool
    public var signing: SigningInfo?

    public init(info: ProcessInfo, capacity: Int = 120) {
        self.info = info
        self.history = CircularBuffer(capacity: capacity)
        self.latest = nil
        self.isNew = false
        self.isTerminated = false
        self.signing = nil
    }
}
