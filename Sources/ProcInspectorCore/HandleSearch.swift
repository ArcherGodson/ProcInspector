import Foundation

/// Global "Find Handle or Dylib" search: scans open FDs across all accessible
/// processes for a filename/path/port substring.
public enum HandleSearch {

    public struct Match: Sendable, Identifiable {
        public var id: String { "\(pid)-\(fd)-\(detail)" }
        public var pid: pid_t
        public var processName: String
        public var fd: Int32
        public var fdType: DeepInspector.FDType
        public var detail: String
    }

    /// Scan all processes for FDs whose detail contains `query` (case-insensitive).
    /// If query parses as a port number, also match socket local/remote ports.
    public static func search(_ query: String, in state: TelemetryState) async -> [Match] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        let isPort = UInt16(q) != nil
        var matches: [Match] = []
        // Snapshot pids to avoid actor hopping cost; run on cooperative pool.
        let pids = state.processes.keys.sorted()
        await withTaskGroup(of: [Match].self) { group in
            var idx = 0
            let chunkSize = 32
            while idx < pids.count {
                let chunk = Array(pids[idx..<min(idx + chunkSize, pids.count)])
                idx += chunkSize
                group.addTask {
                    var local: [Match] = []
                    for pid in chunk {
                        guard let rec = state.processes[pid] else { continue }
                        for fd in DeepInspector.fileDescriptors(pid: pid) {
                            let hay = fd.detail.lowercased()
                            var hit = hay.contains(q)
                            if !hit, isPort {
                                // match ":port" boundary in socket description
                                hit = hay.contains(":\(q) ") || hay.contains(":\(q)[") || hay.hasSuffix(":\(q)")
                            }
                            if hit {
                                local.append(Match(pid: pid, processName: rec.info.name,
                                                   fd: fd.fd, fdType: fd.type, detail: fd.detail))
                            }
                        }
                    }
                    return local
                }
            }
            for await m in group { matches.append(contentsOf: m) }
        }
        return matches.sorted { $0.processName.localizedCaseInsensitiveCompare($1.processName) == .orderedAscending }
    }
}
