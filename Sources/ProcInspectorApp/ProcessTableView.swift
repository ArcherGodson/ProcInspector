import SwiftUI
import Combine
import ProcInspectorCore
import CProcInspector

/// Flattened row model for the process table.
struct ProcRow: Identifiable {
    var id: pid_t { pid }
    var pid: pid_t
    var ppid: pid_t
    var name: String
    var path: String
    var depth: Int
    var hasChildren: Bool
    var isExpanded: Bool
    var record: ProcessRecord
    /// Subtree-aggregated totals (tree mode only); nil in flat mode.
    var agg: MetricTotals?
}

/// All available process-table columns. `allCases` order = display order.
enum ProcColumn: String, CaseIterable, Identifiable {
    case name, pid, cpu, cpuTime, mem, rss, vsize, faults
    case disk, gpu, vram, net, sockets, wakeups, cswitch
    case sign, path, uid, parent, start

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: return "Process"
        case .pid: return "PID"
        case .cpu: return "CPU%"
        case .cpuTime: return "CPU Time"
        case .mem: return "Memory"
        case .rss: return "RSS"
        case .vsize: return "Virt"
        case .faults: return "Faults"
        case .disk: return "Disk"
        case .gpu: return "GPU%"
        case .vram: return "VRAM"
        case .net: return "Net"
        case .sockets: return "Socks"
        case .wakeups: return "Wakeups"
        case .cswitch: return "CSwitch"
        case .sign: return "Signature"
        case .path: return "Path"
        case .uid: return "UID"
        case .parent: return "Parent"
        case .start: return "Started"
        }
    }

    var width: CGFloat {
        switch self {
        case .name: return 190
        case .pid: return 56
        case .cpu: return 120
        case .cpuTime: return 96
        case .mem: return 90
        case .rss: return 80
        case .vsize: return 80
        case .faults: return 70
        case .disk: return 90
        case .gpu: return 80
        case .vram: return 80
        case .net: return 90
        case .sockets: return 50
        case .wakeups: return 85
        case .cswitch: return 80
        case .sign: return 110
        case .path: return 200
        case .uid: return 50
        case .parent: return 110
        case .start: return 80
        }
    }

    /// Numeric columns sort numerically; the rest compare as strings/dates.
    var isNumeric: Bool {
        switch self {
        case .cpu, .cpuTime, .mem, .rss, .vsize, .faults, .disk, .gpu, .vram,
             .net, .sockets, .wakeups, .cswitch, .pid, .uid, .parent:
            return true
        default:
            return false
        }
    }

    /// In tree mode, sorting by these columns uses the sum over the whole
    /// subtree (process + all descendants) instead of the process alone.
    var aggregates: Bool {
        switch self {
        case .cpu, .cpuTime, .mem, .rss, .vsize, .faults, .disk, .gpu, .vram,
             .net, .sockets, .wakeups, .cswitch:
            return true
        default:
            return false
        }
    }

    /// Right-aligned columns (metrics and numeric identity fields).
    /// `.parent` sorts numerically by ppid but displays a name → leading.
    var alignsTrailing: Bool {
        switch self {
        case .name, .sign, .path, .parent: return false
        default: return true
        }
    }

    /// Columns rendered with an inline sparkline.
    var hasSparkline: Bool {
        switch self {
        case .cpu, .mem, .disk, .gpu, .net: return true
        default: return false
        }
    }

    var mandatory: Bool { self == .name || self == .pid }

    /// Default column set in display order.
    static let defaultVisible: [ProcColumn] = [
        .name, .pid, .cpu, .cpuTime, .mem, .disk, .gpu, .net, .sign, .path,
    ]
}

struct ProcessTableView: View {
    @ObservedObject var app: AppState
    @State private var sortKey: ProcColumn = .cpu
    @State private var sortAsc = false
    @State private var headerWidth: CGFloat = 0
    @State private var dragColumn: ProcColumn?
    @State private var resizeCol: ProcColumn?
    @State private var resizeStartW: CGFloat = 0

    /// Visible columns in display order (order is user-reorderable).
    private var columns: [ProcColumn] { app.visibleColumns }

    private var filteredRecords: [pid_t: ProcessRecord] {
        let q = app.searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return app.state.processes }
        var out: [pid_t: ProcessRecord] = [:]
        for (pid, rec) in app.state.processes {
            let info = rec.info
            if info.name.lowercased().contains(q) ||
               String(pid).contains(q) ||
               info.path.lowercased().contains(q) ||
               (rec.signing?.displayName.lowercased().contains(q) ?? false) {
                out[pid] = rec
            }
        }
        return out
    }

    private func makeRow(_ rec: ProcessRecord, depth: Int, hasChildren: Bool,
                         isExpanded: Bool, agg: MetricTotals? = nil) -> ProcRow {
        ProcRow(pid: rec.info.pid, ppid: rec.info.ppid, name: rec.info.name, path: rec.info.path,
                depth: depth, hasChildren: hasChildren, isExpanded: isExpanded,
                record: rec, agg: agg)
    }

    /// Process's own numeric value for a column.
    private func ownValue(_ col: ProcColumn, _ rec: ProcessRecord) -> Double {
        let s = rec.latest
        switch col {
        case .pid: return Double(rec.info.pid)
        case .uid: return Double(rec.info.uid)
        case .parent: return Double(rec.info.ppid)
        case .cpu: return s?.cpuTotal ?? 0
        case .cpuTime: return s?.cpuTimeSeconds ?? 0
        case .mem: return Double(s?.footprint ?? 0)
        case .rss: return Double(s?.rss ?? 0)
        case .vsize: return Double(s?.virtualSize ?? 0)
        case .faults: return Double(s?.pageFaults ?? 0)
        case .disk: return (s?.diskReadBps ?? 0) + (s?.diskWriteBps ?? 0)
        case .gpu: return s?.gpuUtil ?? 0
        case .vram: return Double(s?.gpuVram ?? 0)
        case .net: return (s?.netRxBps ?? 0) + (s?.netTxBps ?? 0)
        case .sockets: return Double(s?.socketCount ?? 0)
        case .wakeups: return s?.idleWakeupsPerSec ?? 0
        case .cswitch: return s?.contextSwitchesPerSec ?? 0
        default: return 0
        }
    }

    /// Subtree-aggregated numeric value for a column.
    private func aggValue(_ col: ProcColumn, _ t: MetricTotals) -> Double {
        switch col {
        case .cpu: return t.cpuTotal
        case .cpuTime: return t.cpuTimeSeconds
        case .mem: return t.footprint
        case .rss: return t.rss
        case .vsize: return t.virtualSize
        case .faults: return t.pageFaults
        case .disk: return t.diskReadBps + t.diskWriteBps
        case .gpu: return t.gpuUtil
        case .vram: return t.gpuVram
        case .net: return t.netRxBps + t.netTxBps
        case .sockets: return t.socketCount
        case .wakeups: return t.idleWakeupsPerSec
        case .cswitch: return t.contextSwitchesPerSec
        default: return 0
        }
    }

    private func numericValue(_ col: ProcColumn, _ rec: ProcessRecord,
                              _ totals: [pid_t: MetricTotals]?) -> Double {
        if col.aggregates, let t = totals?[rec.info.pid] {
            return aggValue(col, t)
        }
        return ownValue(col, rec)
    }

    /// Comparator for two process records. `totals` is non-nil in tree mode
    /// and enables subtree-aggregated sorting.
    private func less(_ a: ProcessRecord, _ b: ProcessRecord,
                      totals: [pid_t: MetricTotals]?) -> Bool {
        let col = sortKey
        // CPU Time: processes whose taskinfo was inaccessible (no root)
        // have no data — always sort them last, in both directions.
        if col == .cpuTime {
            func known(_ r: ProcessRecord) -> Bool {
                if col.aggregates, let t = totals?[r.info.pid] { return t.cpuTimeKnown }
                return r.latest?.cpuTimeKnown ?? false
            }
            let ak = known(a), bk = known(b)
            if ak != bk { return ak }
        }
        if col.isNumeric {
            let av = numericValue(col, a, totals)
            let bv = numericValue(col, b, totals)
            if av != bv { return sortAsc ? av < bv : av > bv }
        }
        switch col {
        case .name:
            let c = a.info.name.localizedCaseInsensitiveCompare(b.info.name)
            if c != .orderedSame {
                return sortAsc ? c == .orderedAscending : c == .orderedDescending
            }
        case .sign:
            let an = a.signing?.displayName ?? ""
            let bn = b.signing?.displayName ?? ""
            let c = an.localizedCaseInsensitiveCompare(bn)
            if c != .orderedSame {
                return sortAsc ? c == .orderedAscending : c == .orderedDescending
            }
        case .path:
            let c = a.info.path.localizedCaseInsensitiveCompare(b.info.path)
            if c != .orderedSame {
                return sortAsc ? c == .orderedAscending : c == .orderedDescending
            }
        case .start:
            let at = a.info.startTime ?? .distantPast
            let bt = b.info.startTime ?? .distantPast
            if at != bt { return sortAsc ? at < bt : at > bt }
        default:
            break
        }
        // stable tie-break
        return a.info.pid < b.info.pid
    }

    /// Visible rows respecting collapse state, filter and sorting.
    private var rows: [ProcRow] {
        let recs = filteredRecords
        var out: [ProcRow] = []
        if !app.treeMode {
            var flat = recs.values.map { makeRow($0, depth: 0, hasChildren: false, isExpanded: false) }
            flat.sort { less($0.record, $1.record, totals: nil) }
            out = flat
        } else {
            // Build tree from filtered set; orphans become roots.
            let tree = ProcessTree.build(records: recs)
            // Subtree totals over the FULL process set so aggregates include
            // descendants that are hidden by the current search filter.
            let totals = ProcessTree.subtreeTotals(ProcessTree.build(records: app.state.processes))

            func sortNodes(_ nodes: [ProcessTree.Node]) -> [ProcessTree.Node] {
                nodes.map { n -> ProcessTree.Node in
                    var m = n
                    m.children = sortNodes(n.children).sorted {
                        less($0.record, $1.record, totals: totals)
                    }
                    return m
                }.sorted { less($0.record, $1.record, totals: totals) }
            }

            func walk(_ nodes: [ProcessTree.Node], depth: Int) {
                for node in nodes {
                    let pid = node.record.info.pid
                    let kids = node.children
                    let expanded = !app.collapsed.contains(pid)
                    out.append(makeRow(node.record, depth: depth,
                                       hasChildren: !kids.isEmpty, isExpanded: expanded,
                                       agg: totals[node.record.info.pid]))
                    if expanded { walk(kids, depth: depth + 1) }
                }
            }
            walk(sortNodes(tree), depth: 0)
        }
        return out
    }

    var body: some View {
        VStack(spacing: 0) {
            // column headers (drag a header sideways to reorder columns live)
            HStack(spacing: 0) {
                ForEach(columns) { col in
                    header(col, flexible: col == columns.last)
                        .gesture(headerGesture(for: col))
                }
            }
            .font(Theme.mono(9)).foregroundColor(Theme.dim)
            .coordinateSpace(name: "procHeaderRow")
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { headerWidth = $0 }
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(Theme.panel)

            ScrollView {
                let visible = rows
                let memMax = visible.map { Double($0.record.latest?.footprint ?? 0) }.max() ?? 1
                LazyVStack(spacing: 0) {
                    ForEach(visible) { row in
                        ProcessRowView(row: row, app: app, sortMemMax: memMax, columns: columns)
                            .onTapGesture(count: 2) { app.openCard(row.pid) }
                            .contextMenu { contextMenu(row) }
                    }
                }
            }
        }
        .background(Theme.bg)
    }

    /// Single gesture per header: a press with little movement is a tap
    /// (sort); a clear horizontal drag reorders the column live — the column
    /// jumps to the slot under the cursor with no animation, and the order
    /// is already final when the button is released.
    private func headerGesture(for col: ProcColumn) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("procHeaderRow"))
            .onChanged { v in
                let t = v.translation
                if dragColumn == nil,
                   abs(t.width) > 6, abs(t.width) > abs(t.height) * 1.5 {
                    dragColumn = col
                }
                guard dragColumn == col else { return }
                let idx = insertionIndex(forX: v.location.x, dragged: col)
                let current = columns.firstIndex(of: col) ?? 0
                if idx != current { app.moveColumn(col, toIndex: idx) }
            }
            .onEnded { v in
                let moved = abs(v.translation.width) > 6 || abs(v.translation.height) > 6
                let wasDragging = dragColumn == col
                dragColumn = nil
                guard !moved, !wasDragging else { return }
                // tap → sort
                if sortKey == col {
                    sortAsc.toggle()
                } else {
                    sortKey = col
                    // text columns default to ascending, metrics to descending
                    sortAsc = !col.isNumeric
                }
            }
    }

    /// Maps a pointer x-position to an insertion index among the columns
    /// *excluding* the dragged one. Left half of a header → insert before it,
    /// right half → after it. Dropping on the dragged column itself is a no-op.
    private func insertionIndex(forX x: CGFloat, dragged: ProcColumn) -> Int {
        let cols = columns
        guard !cols.isEmpty else { return 0 }
        var fixed: CGFloat = 0
        if cols.count > 1 { for c in cols.dropLast() { fixed += app.columnWidth(c) } }
        var acc: CGFloat = 0
        var othersIdx = 0
        for (i, c) in cols.enumerated() {
            // last visible column absorbs the flexible leftover width
            let cw = app.columnWidth(c)
            let w = i == cols.count - 1 ? max(cw, headerWidth - fixed) : cw
            if c == dragged {
                if x <= acc + w { return othersIdx } // dropped on itself → keep place
                acc += w
                continue
            }
            if x < acc + w / 2 { return othersIdx }
            acc += w
            othersIdx += 1
        }
        return othersIdx
    }

    /// Drag a column's trailing separator to resize it (live, persisted).
    private func resizeGesture(for col: ProcColumn) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { v in
                if resizeCol != col {
                    resizeCol = col
                    resizeStartW = app.columnWidth(col)
                }
                let w = min(max(resizeStartW + v.translation.width, 48), 800)
                app.setColumnWidth(col, w)
            }
            .onEnded { _ in resizeCol = nil }
    }

    private func header(_ col: ProcColumn, flexible: Bool) -> some View {
        HStack(spacing: 2) {
            if sortKey == col {
                Image(systemName: sortAsc ? "arrow.up" : "arrow.down")
                    .font(.system(size: 7, weight: .bold))
            }
            Text(col.title)
        }
        .frame(width: app.columnWidth(col), alignment: col.alignsTrailing ? .trailing : .leading)
        .frame(maxWidth: flexible ? .infinity : nil,
               alignment: col.alignsTrailing ? .trailing : .leading)
        .overlay(alignment: .trailing) {
            if !flexible {
                Rectangle().fill(Theme.grid.opacity(0.6)).frame(width: 0.5)
            }
        }
        .overlay(alignment: .trailing) {
            if !flexible {
                // invisible resize handle on the column boundary
                Color.clear
                    .frame(width: 7)
                    .contentShape(Rectangle())
                    .highPriorityGesture(resizeGesture(for: col))
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
            }
        }
        .contentShape(Rectangle())
        .background(dragColumn == col ? Theme.grid.opacity(0.6) : .clear)
        .foregroundColor(sortKey == col ? Theme.fg : Theme.dim)
    }

    @ViewBuilder
    private func contextMenu(_ row: ProcRow) -> some View {
        Button("Kill (SIGKILL)") { app.kill(row.pid, sig: SIGKILL) }
        Button("Terminate (SIGTERM)") { app.kill(row.pid, sig: SIGTERM) }
        Button("Suspend (SIGSTOP)") { app.kill(row.pid, sig: SIGSTOP) }
        Button("Resume (SIGCONT)") { app.kill(row.pid, sig: SIGCONT) }
        Divider()
        Button("Kill Process Tree") { app.killTree(row.pid) }
        Divider()
        Button("Set Priority: High") { app.setPriority(row.pid, nice: -10) }
        Button("Set Priority: Normal") { app.setPriority(row.pid, nice: 0) }
        Button("Set Priority: Low") { app.setPriority(row.pid, nice: 10) }
        Divider()
        Button("Reveal Binary in Finder") {
            if !row.path.isEmpty { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.path)]) }
        }
        Button("Copy PID") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString("\(row.pid)", forType: .string) }
        Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(row.path, forType: .string) }
        Button("Open Inspector Card") { app.openCard(row.pid) }
    }
}

struct ProcessRowView: View {
    let row: ProcRow
    @ObservedObject var app: AppState
    let sortMemMax: Double
    let columns: [ProcColumn]

    private var rec: ProcessRecord { row.record }
    private var latest: MetricSample? { rec.latest }
    private var hist: [MetricSample] { rec.history.elements }

    private var rowBg: Color {
        if rec.isTerminated { return Theme.deadProc.opacity(0.5) }
        if rec.isNew { return Theme.newProc.opacity(0.5) }
        return rec.info.isSystem ? Theme.rootTint : .clear
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(columns) { col in
                cell(col, flexible: col == columns.last)
            }
        }
        .frame(height: 22)
        .padding(.horizontal, 6)
        .background(rowBg)
    }

    /// Applies the column's fixed width (or flexible space for the last
    /// visible column), alignment and a trailing gridline separator.
    private func framed<V: View>(_ v: V, _ col: ProcColumn, flexible: Bool) -> some View {
        v
            .frame(width: flexible ? nil : app.columnWidth(col),
                   alignment: col.alignsTrailing ? .trailing : .leading)
            .frame(maxWidth: flexible ? .infinity : nil,
                   alignment: col.alignsTrailing ? .trailing : .leading)
            .overlay(alignment: .trailing) {
                if !flexible {
                    Rectangle().fill(Theme.grid.opacity(0.6)).frame(width: 0.5)
                }
            }
    }

    @ViewBuilder
    private func cell(_ col: ProcColumn, flexible: Bool) -> some View {
        switch col {
        case .name: framed(nameCell, col, flexible: flexible)
        case .pid: framed(Text("\(row.pid)").font(Theme.mono(10)).foregroundColor(Theme.dim), col, flexible: flexible)
        case .cpu: framed(cpuCell, col, flexible: flexible)
        case .cpuTime: framed(cpuTimeCell, col, flexible: flexible)
        case .mem: framed(memCell, col, flexible: flexible)
        case .rss: framed(Text(Fmt.bytes(latest?.rss ?? 0)).font(Theme.mono(10)).foregroundColor(Theme.memory), col, flexible: flexible)
        case .vsize: framed(Text(Fmt.bytes(latest?.virtualSize ?? 0)).font(Theme.mono(10)).foregroundColor(Theme.dim), col, flexible: flexible)
        case .faults: framed(Text(Fmt.count(latest?.pageFaults ?? 0)).font(Theme.mono(10)).foregroundColor(Theme.dim), col, flexible: flexible)
        case .disk: framed(diskCell, col, flexible: flexible)
        case .gpu: framed(gpuCell, col, flexible: flexible)
        case .vram: framed(Text(Fmt.bytes(latest?.gpuVram ?? 0)).font(Theme.mono(10)).foregroundColor(Theme.gpu), col, flexible: flexible)
        case .net: framed(netCell, col, flexible: flexible)
        case .sockets: framed(Text("\(latest?.socketCount ?? 0)").font(Theme.mono(10)).foregroundColor(Theme.network), col, flexible: flexible)
        case .wakeups: framed(Text(Fmt.rate(latest?.idleWakeupsPerSec ?? 0)).font(Theme.mono(10)).foregroundColor(Theme.dim), col, flexible: flexible)
        case .cswitch: framed(Text(Fmt.rate(latest?.contextSwitchesPerSec ?? 0)).font(Theme.mono(10)).foregroundColor(Theme.dim), col, flexible: flexible)
        case .sign: framed(signCell, col, flexible: flexible)
        case .path: framed(pathCell, col, flexible: flexible)
        case .uid: framed(Text("\(rec.info.uid)").font(Theme.mono(10)).foregroundColor(Theme.dim), col, flexible: flexible)
        case .parent: framed(parentCell, col, flexible: flexible)
        case .start: framed(Text(Fmt.age(rec.info.startTime)).font(Theme.mono(10)).foregroundColor(Theme.dim), col, flexible: flexible)
        }
    }

    /// Sparkline fills the left part of the cell, the numeric value sits in
    /// its own right-aligned zone — graph and number never touch.
    private func sparkCell<V: View>(_ spark: V, _ text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            spark.frame(maxWidth: .infinity)
            Text(text).font(Theme.mono(10)).foregroundColor(color)
                .frame(width: 52, alignment: .trailing)
        }
    }

    private var nameCell: some View {
        HStack(spacing: 2) {
            if row.hasChildren {
                Button {
                    if app.collapsed.contains(row.pid) { app.collapsed.remove(row.pid) }
                    else { app.collapsed.insert(row.pid) }
                } label: {
                    Image(systemName: row.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8)).foregroundColor(Theme.dim)
                }
                .buttonStyle(.plain)
            } else {
                Text("").frame(width: 10)
            }
            Text(row.name)
                .font(Theme.mono(10)).foregroundColor(Theme.fg)
                .lineLimit(1).truncationMode(.middle)
        }
        .padding(.leading, CGFloat(row.depth) * 12)
    }

    private var cpuCell: some View {
        sparkCell(
            Sparkline(valuesA: hist.map(\.cpuUser), valuesB: hist.map(\.cpuSystem),
                      colorA: Theme.cpuUser, colorB: Theme.cpuKernel, maxValue: nil)
                .frame(height: 14),
            Fmt.pct(latest?.cpuTotal ?? 0), color: Theme.fg)
    }

    private var memCell: some View {
        sparkCell(
            Sparkline(valuesA: hist.map { Double($0.footprint) / sortMemMax },
                      colorA: Theme.memory, maxValue: nil)
                .frame(height: 14),
            Fmt.bytes(latest?.footprint ?? 0), color: Theme.memory)
    }

    private var diskCell: some View {
        sparkCell(
            Sparkline(valuesA: hist.map { $0.diskReadBps + $0.diskWriteBps },
                      colorA: Theme.disk, maxValue: nil)
                .frame(height: 14),
            Fmt.rate((latest?.diskReadBps ?? 0) + (latest?.diskWriteBps ?? 0)), color: Theme.disk)
    }

    private var gpuCell: some View {
        sparkCell(
            Sparkline(valuesA: hist.map(\.gpuUtil), colorA: Theme.gpu, maxValue: nil)
                .frame(height: 14),
            Fmt.pct(latest?.gpuUtil ?? 0), color: Theme.gpu)
    }

    private var netCell: some View {
        sparkCell(
            Sparkline(valuesA: hist.map { $0.netRxBps + $0.netTxBps },
                      colorA: Theme.network, maxValue: nil)
                .frame(height: 14),
            Fmt.rate((latest?.netRxBps ?? 0) + (latest?.netTxBps ?? 0)), color: Theme.network)
    }

    /// Own CPU time; in tree mode parents also show the subtree total in
    /// parentheses — that is the value the column sorts by.
    private var cpuTimeCell: some View {
        let ownKnown = latest?.cpuTimeKnown == true
        var text = ownKnown ? Fmt.duration(latest?.cpuTimeSeconds ?? 0) : "—"
        if let agg = row.agg, row.hasChildren, agg.cpuTimeKnown {
            let total = Fmt.duration(agg.cpuTimeSeconds)
            if total != text { text += " (\(total))" }
        }
        return Text(text)
            .font(Theme.mono(9)).foregroundColor(Theme.dim)
            .lineLimit(1)
    }

    private var signCell: some View {
        Text(rec.signing?.displayName ?? "…")
            .font(Theme.mono(9))
            .foregroundColor(signColor)
            .lineLimit(1)
    }

    private var pathCell: some View {
        Text(row.path).font(Theme.mono(9)).foregroundColor(Theme.dim)
            .lineLimit(1).truncationMode(.middle)
    }

    private var parentCell: some View {
        let ppid = rec.info.ppid
        let pname = ppid == 0 ? "—" : (app.state.processes[ppid]?.info.name ?? "\(ppid)")
        return Text(pname).font(Theme.mono(9)).foregroundColor(Theme.dim)
            .lineLimit(1).truncationMode(.middle)
    }

    private var signColor: Color {
        switch rec.signing?.status {
        case .apple: return Theme.cpuUser
        case .signed: return Theme.memory
        case .adhoc: return Theme.gpu
        case .unsigned: return Theme.cpuKernel
        default: return Theme.dim
        }
    }
}
