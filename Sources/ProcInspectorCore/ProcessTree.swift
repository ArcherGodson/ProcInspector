import Foundation

/// Builds a parent→children tree from flat ProcessRecords.
public enum ProcessTree {

    public struct Node: Sendable {
        public var record: ProcessRecord
        public var children: [Node]
        public var depth: Int

        public init(record: ProcessRecord, children: [Node] = [], depth: Int = 0) {
            self.record = record; self.children = children; self.depth = depth
        }
    }

    /// Roots (ppid not present or ppid==0/1 handling: ppid==1 still child of launchd).
    /// launchd (pid 1) is root; orphans attach to a synthetic root.
    public static func build(records: [pid_t: ProcessRecord]) -> [Node] {
        var childrenOf: [pid_t: [ProcessRecord]] = [:]
        var roots: [ProcessRecord] = []
        for rec in records.values {
            if rec.info.ppid == 0 || rec.info.ppid == rec.info.pid || !records.keys.contains(rec.info.ppid) {
                roots.append(rec)
            } else {
                childrenOf[rec.info.ppid, default: []].append(rec)
            }
        }
        func makeNode(_ rec: ProcessRecord, depth: Int) -> Node {
            let kids = (childrenOf[rec.info.pid] ?? []).sorted { $0.info.name.localizedCaseInsensitiveCompare($1.info.name) == .orderedAscending }
            return Node(record: rec, children: kids.map { makeNode($0, depth: depth + 1) }, depth: depth)
        }
        return roots.sorted { $0.info.name.localizedCaseInsensitiveCompare($1.info.name) == .orderedAscending }
            .map { makeNode($0, depth: 0) }
    }

    /// Flatten tree depth-first for table display.
    public static func flatten(_ nodes: [Node]) -> [(node: Node, visible: Bool)] {
        var out: [(Node, Bool)] = []
        func walk(_ n: Node, _ visible: Bool) {
            out.append((n, visible))
            for c in n.children { walk(c, visible) }
        }
        for n in nodes { walk(n, true) }
        return out
    }

    /// Subtree-aggregated metric totals keyed by pid. Each node's total
    /// includes its own latest sample plus all descendants' samples.
    public static func subtreeTotals(_ nodes: [Node]) -> [pid_t: MetricTotals] {
        var out: [pid_t: MetricTotals] = [:]
        func walk(_ n: Node) -> MetricTotals {
            var t = n.record.latest.map { MetricTotals(sample: $0) } ?? MetricTotals()
            for c in n.children { t.add(walk(c)) }
            out[n.record.info.pid] = t
            return t
        }
        for n in nodes { _ = walk(n) }
        return out
    }

    /// Descendant pids of `pid` (excluding pid itself).
    public static func descendants(of pid: pid_t, in records: [pid_t: ProcessRecord]) -> [pid_t] {
        var result: [pid_t] = []
        var queue = [pid_t]()
        for rec in records.values where rec.info.ppid == pid { queue.append(rec.info.pid) }
        while let p = queue.popLast() {
            result.append(p)
            for rec in records.values where rec.info.ppid == p { queue.append(rec.info.pid) }
        }
        return result
    }
}
