import SwiftUI
import Combine
import AppKit
import ProcInspectorCore
import CProcInspector

/// Manages one NSWindow per inspected process.
@MainActor
final class CardWindowManager {
    static let shared = CardWindowManager()
    private var windows: [pid_t: NSWindow] = [:]

    func open(pid: pid_t, name: String) {
        if let w = windows[pid] {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = ProcessCardView(pid: pid, processName: name)
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 620),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "\(name) (PID \(pid)) — Properties"
        window.contentView = hosting
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        windows[pid] = window
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.windows.removeValue(forKey: pid) }
        }
    }
}

struct ProcessCardView: View {
    let pid: pid_t
    let processName: String
    @State private var tab = 0
    @State private var record: ProcessRecord?
    @State private var fds: [DeepInspector.FileDescriptor] = []
    @State private var regions: [DeepInspector.Region] = []
    @State private var threads: [DeepInspector.ThreadInfo] = []
    @State private var procArgs: ProcArgs.Result?
    @State private var bsd: (name: String, ppid: pid_t, uid: uid_t, gid: gid_t, startSec: Int, startUsec: Int32)?
    @State private var signing: SigningInfo?
    @State private var strings: [String] = []
    @State private var stringsLoading = false
    @State private var stringsQuery = ""
    @State private var fdQuery = ""
    @State private var autoRefresh = true
    @State private var regionQuery = ""
    @State private var protected_ = false
    @State private var timer = Timer.publish(every: 1.0, on: .main, in: .common).autoconnect()

    private var engine: TelemetryEngine { AppState.sharedEngine }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.grid)
            tabBar
            Divider().overlay(Theme.grid)
            content
        }
        .background(Theme.bg)
        .onReceive(timer) { _ in refresh() }
        .onAppear { refresh(); loadDeep() }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(processName).font(Theme.mono(13)).foregroundColor(Theme.fg)
                Text("PID \(pid)" + (bsd.map { "  PPID \($0.ppid)" } ?? ""))
                    .font(Theme.mono(10)).foregroundColor(Theme.dim)
            }
            Spacer()
            if protected_ {
                Text("SIP Protected").font(Theme.mono(9)).foregroundColor(Theme.gpu)
            }
            if let s = signing {
                Text(s.displayName).font(Theme.mono(9))
                    .foregroundColor(s.status == .apple ? Theme.cpuUser : s.status == .signed ? Theme.memory : Theme.cpuKernel)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Theme.panel)
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            tabBtn("Performance", 0)
            tabBtn("Handles", 1)
            tabBtn("Dylibs", 2)
            tabBtn("Threads", 3)
            tabBtn("Info", 4)
            tabBtn("Strings", 5)
            Spacer()
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(Theme.panel)
    }

    private func tabBtn(_ t: String, _ i: Int) -> some View {
        Button(t) { tab = i }
            .buttonStyle(.plain)
            .font(Theme.mono(10))
            .foregroundColor(tab == i ? Theme.fg : Theme.dim)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(tab == i ? Theme.grid : .clear)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch tab {
        case 0: performanceTab
        case 1: handlesTab
        case 2: dylibsTab
        case 3: threadsTab
        case 4: infoTab
        default: stringsTab
        }
    }

    // MARK: Tab 1: Performance

    private var perfHist: [MetricSample] { record?.history.elements ?? [] }

    private var performanceTab: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                histCard("CPU (User vs Kernel %)", a: perfHist.map(\.cpuUser), b: perfHist.map(\.cpuSystem),
                         ca: Theme.cpuUser, cb: Theme.cpuKernel, cur: latest?.cpuTotal, maxV: 100)
                histCard("Physical Memory (bytes)", a: perfHist.map { Double($0.footprint) },
                         ca: Theme.memory, cur: latest.map { Double($0.footprint) })
                histCard("Page Faults", a: perfHist.map { Double($0.pageFaults) },
                         ca: Theme.memory, cur: latest.map { Double($0.pageFaults) })
                histCard("Disk I/O (bytes/s)", a: perfHist.map(\.diskReadBps), b: perfHist.map(\.diskWriteBps),
                         ca: Theme.disk, cb: Theme.disk.opacity(0.6),
                         cur: latest.map { $0.diskReadBps + $0.diskWriteBps })
                histCard("GPU Util (%)", a: perfHist.map(\.gpuUtil),
                         ca: Theme.gpu, cur: latest?.gpuUtil, maxV: 100)
                histCard("Network (bytes/s)", a: perfHist.map(\.netRxBps), b: perfHist.map(\.netTxBps),
                         ca: Theme.network, cb: Theme.network.opacity(0.6),
                         cur: latest.map { $0.netRxBps + $0.netTxBps })
                histCard("Idle Wakeups (/s)", a: perfHist.map(\.idleWakeupsPerSec),
                         ca: Theme.gpu, cur: latest?.idleWakeupsPerSec)
                histCard("Context Switches (/s)", a: perfHist.map(\.contextSwitchesPerSec),
                         ca: Theme.gpu, cur: latest?.contextSwitchesPerSec)
            }
            .padding(8)
        }
    }

    private var latest: MetricSample? { record?.latest }

    private func histCard(_ title: String, a: [Double], b: [Double] = [], ca: Color, cb: Color? = nil,
                          cur: Double?, maxV: Double? = nil) -> some View {
        let vals = a + b
        let stats = stats(vals)
        return VStack(alignment: .leading, spacing: 2) {
            Text(title).font(Theme.mono(9)).foregroundColor(Theme.dim)
            HistogramView(samplesA: a, samplesB: b, colorA: ca, colorB: cb,
                          maxValue: maxV ?? (vals.max() ?? 1) * 1.1,
                          current: cur, minMax: stats)
        }
    }

    private func stats(_ v: [Double]) -> (min: Double, max: Double, avg: Double)? {
        guard !v.isEmpty else { return nil }
        return (v.min() ?? 0, v.max() ?? 0, v.reduce(0, +) / Double(v.count))
    }

    // MARK: Tab 2: Handles

    private var filteredFDs: [DeepInspector.FileDescriptor] {
        let q = fdQuery.lowercased()
        guard !q.isEmpty else { return fds }
        return fds.filter { $0.detail.lowercased().contains(q) || $0.type.rawValue.contains(q) }
    }

    private var handlesTab: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Filter fd/path/socket…", text: $fdQuery)
                    .textFieldStyle(.plain).font(Theme.mono(10))
                    .padding(4).background(Theme.panel)
                    .overlay(Rectangle().stroke(Theme.grid, lineWidth: 0.5))
                Toggle("Auto", isOn: $autoRefresh).toggleStyle(.checkbox)
                    .font(Theme.mono(9)).foregroundColor(Theme.dim)
                Button("Refresh") { loadFDs() }.font(Theme.mono(9))
            }
            .padding(6)
            List(filteredFDs) { fd in
                HStack {
                    Text("\(fd.fd)").font(Theme.mono(10)).foregroundColor(Theme.dim).frame(width: 40, alignment: .trailing)
                    Text(fd.type.rawValue.uppercased()).font(Theme.mono(9))
                        .foregroundColor(fdColor(fd.type)).frame(width: 70, alignment: .leading)
                    Text(fd.detail).font(Theme.mono(10)).foregroundColor(Theme.fg)
                        .lineLimit(1).truncationMode(.middle)
                }
                .listRowBackground(Theme.bg)
            }
            .scrollContentBackground(.hidden)
        }
    }

    private func fdColor(_ t: DeepInspector.FDType) -> Color {
        switch t {
        case .vnode: return Theme.memory
        case .socket: return Theme.network
        case .pipe, .kqueue, .shm, .event, .channel, .nexus: return Theme.gpu
        default: return Theme.dim
        }
    }

    // MARK: Tab 3: Dylibs / Regions

    private var filteredRegions: [DeepInspector.Region] {
        let q = regionQuery.lowercased()
        guard !q.isEmpty else { return regions }
        return regions.filter { $0.path.lowercased().contains(q) }
    }

    private var dylibsTab: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Filter path…", text: $regionQuery)
                    .textFieldStyle(.plain).font(Theme.mono(10))
                    .padding(4).background(Theme.panel)
                    .overlay(Rectangle().stroke(Theme.grid, lineWidth: 0.5))
                Text("\(regions.count) file-backed regions")
                    .font(Theme.mono(9)).foregroundColor(Theme.dim)
                Button("Reload") { loadRegions() }.font(Theme.mono(9))
            }
            .padding(6)
            List(filteredRegions) { r in
                HStack {
                    Text(r.path).font(Theme.mono(10)).foregroundColor(Theme.fg)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(Fmt.bytes(r.size)).font(Theme.mono(9)).foregroundColor(Theme.dim)
                    Text(String(format: "0x%llx", r.address)).font(Theme.mono(9)).foregroundColor(Theme.dim)
                }
                .listRowBackground(Theme.bg)
            }
            .scrollContentBackground(.hidden)
        }
    }

    // MARK: Tab 4: Threads

    private var threadsTab: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(threads.count) threads").font(Theme.mono(9)).foregroundColor(Theme.dim)
                Spacer()
                Button("Reload") { loadThreads() }.font(Theme.mono(9))
            }
            .padding(6)
            List(threads) { t in
                HStack {
                    Text(String(format: "0x%llx", t.threadId)).font(Theme.mono(10)).foregroundColor(Theme.dim).frame(width: 110, alignment: .trailing)
                    Text(t.stateName).font(Theme.mono(10))
                        .foregroundColor(t.runState == 1 ? Theme.cpuUser : Theme.dim)
                        .frame(width: 90, alignment: .leading)
                    Text("user \(t.userTime)µs").font(Theme.mono(9)).foregroundColor(Theme.dim)
                    Text("sys \(t.systemTime)µs").font(Theme.mono(9)).foregroundColor(Theme.dim)
                    Text("susp \(t.suspendCount)").font(Theme.mono(9)).foregroundColor(Theme.dim)
                }
                .listRowBackground(Theme.bg)
            }
            .scrollContentBackground(.hidden)
        }
    }

    // MARK: Tab 5: Info / Security

    private var infoTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                infoSection("Process") {
                    infoRow("Name", processName)
                    infoRow("PID", "\(pid)")
                    infoRow("PPID", bsd.map { "\($0.ppid)" } ?? "?")
                    infoRow("Path", ProcInfo.path(pid))
                    if let st = bsd?.startSec, st > 0 {
                        infoRow("Started", Date(timeIntervalSince1970: TimeInterval(st)).formatted(date: .abbreviated, time: .standard))
                    }
                    if let st = bsd?.startSec, st > 0 {
                        infoRow("Uptime", "\(Int(Date().timeIntervalSince(Date(timeIntervalSince1970: TimeInterval(st)))))s")
                    }
                    infoRow("UID", bsd.map { "\($0.uid)" } ?? "?")
                    infoRow("GID", bsd.map { "\($0.gid)" } ?? "?")
                    infoRow("Elevated app", AppState.sharedIsRoot ? "yes" : "no")
                }
                infoSection("Code Signing") {
                    if let s = signing {
                        infoRow("Status", s.displayName)
                        if let t = s.teamID { infoRow("Team ID", t) }
                        if let i = s.identifier { infoRow("Identifier", i) }
                        if let e = s.entitlements {
                            infoRow("Entitlements", "\(e.count) keys")
                            ForEach(e.keys.sorted(), id: \.self) { k in
                                infoRow("  \(k)", "\(e[k] ?? "")")
                            }
                        }
                    } else {
                        Text("…").font(Theme.mono(10)).foregroundColor(Theme.dim)
                    }
                }
                infoSection("Arguments (argv)") {
                    ForEach(procArgs?.arguments ?? [], id: \.self) { a in
                        Text(a).font(Theme.mono(10)).foregroundColor(Theme.fg).textSelection(.enabled)
                    }
                    if procArgs == nil { Text(ProtectedValue.accessDenied).font(Theme.mono(10)).foregroundColor(Theme.gpu) }
                }
                infoSection("Environment") {
                    ForEach((procArgs?.environment ?? [:]).sorted(by: { $0.key < $1.key }), id: \.key) { k, v in
                        HStack {
                            Text(k).font(Theme.mono(10)).foregroundColor(Theme.memory).frame(width: 220, alignment: .leading)
                            Text(v).font(Theme.mono(10)).foregroundColor(Theme.fg).textSelection(.enabled)
                        }
                    }
                    if procArgs == nil { Text(ProtectedValue.accessDenied).font(Theme.mono(10)).foregroundColor(Theme.gpu) }
                }
            }
            .padding(10)
        }
    }

    private func infoSection<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased()).font(Theme.mono(9)).foregroundColor(Theme.dim)
            content()
        }
    }

    private func infoRow(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top) {
            Text(k).font(Theme.mono(10)).foregroundColor(Theme.dim).frame(width: 110, alignment: .leading)
            Text(v).font(Theme.mono(10)).foregroundColor(Theme.fg).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Tab 6: Strings

    private var filteredStrings: [String] {
        let q = stringsQuery.lowercased()
        guard !q.isEmpty else { return strings }
        return strings.filter { $0.lowercased().contains(q) }
    }

    private var stringsTab: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Filter strings…", text: $stringsQuery)
                    .textFieldStyle(.plain).font(Theme.mono(10))
                    .padding(4).background(Theme.panel)
                    .overlay(Rectangle().stroke(Theme.grid, lineWidth: 0.5))
                if stringsLoading { ProgressView().controlSize(.small) }
                Text("\(strings.count) strings").font(Theme.mono(9)).foregroundColor(Theme.dim)
                Button(strings.isEmpty ? "Extract" : "Re-extract") { loadStrings() }.font(Theme.mono(9))
            }
            .padding(6)
            List(filteredStrings.prefix(20_000), id: \.self) { s in
                Text(s).font(Theme.mono(10)).foregroundColor(Theme.fg)
                    .textSelection(.enabled)
                    .listRowBackground(Theme.bg)
            }
            .scrollContentBackground(.hidden)
        }
    }

    // MARK: - Data loading

    private func refresh() {
        Task {
            let rec = await engine.record(for: pid)
            await MainActor.run { record = rec }
            if autoRefresh && tab == 1 { loadFDs() }
        }
    }

    private func loadDeep() {
        Task.detached(priority: .userInitiated) {
            let b = ProcInfo.bsdInfo(pid)
            let args = ProcArgs.parse(pid: pid)
            let path = ProcInfo.path(pid)
            let sign = path.isEmpty ? nil : await CodeSigning.SigningCache.shared.info(forPath: path)
            await MainActor.run {
                bsd = b; procArgs = args; signing = sign
                protected_ = args == nil && ProcInfo.taskInfo(pid) == nil
            }
        }
        loadFDs(); loadRegions(); loadThreads()
    }

    private func loadFDs() {
        Task.detached(priority: .userInitiated) {
            let list = DeepInspector.fileDescriptors(pid: pid)
            await MainActor.run { fds = list }
        }
    }

    private func loadRegions() {
        Task.detached(priority: .userInitiated) {
            let list = DeepInspector.regions(pid: pid)
            await MainActor.run { regions = list }
        }
    }

    private func loadThreads() {
        Task.detached(priority: .userInitiated) {
            let list = DeepInspector.threads(pid: pid)
            await MainActor.run { threads = list }
        }
    }

    private func loadStrings() {
        guard !stringsLoading else { return }
        stringsLoading = true
        Task.detached(priority: .userInitiated) {
            let path = ProcInfo.path(pid)
            var all = DeepInspector.strings(fromFile: path, minLength: 5, maxResults: 100_000)
            // dedupe preserve order
            var seen = Set<String>(); all = all.filter { seen.insert($0).inserted }
            let mem = DeepInspector.stringsFromMemory(pid: pid, maxBytes: 32 * 1024 * 1024)
            for s in mem where !seen.contains(s) { seen.insert(s); all.append(s) }
            await MainActor.run { strings = all; stringsLoading = false }
        }
    }
}
