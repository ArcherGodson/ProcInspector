import Foundation
import Combine
import SwiftUI
import ProcInspectorCore
import CProcInspector

/// Byte/rate formatting helpers.
enum Fmt {
    static func bytes(_ v: UInt64) -> String {
        let d = Double(v)
        if d >= 1e12 { return String(format: "%.1fT", d / 1e12) }
        if d >= 1e9 { return String(format: "%.1fG", d / 1e9) }
        if d >= 1e6 { return String(format: "%.1fM", d / 1e6) }
        if d >= 1e3 { return String(format: "%.1fK", d / 1e3) }
        return "\(v)"
    }
    static func rate(_ v: Double) -> String {
        if v >= 1e9 { return String(format: "%.2fG/s", v / 1e9) }
        if v >= 1e6 { return String(format: "%.1fM/s", v / 1e6) }
        if v >= 1e3 { return String(format: "%.0fK/s", v / 1e3) }
        return String(format: "%.0f/s", v)
    }
    static func pct(_ v: Double) -> String { String(format: "%.1f%%", v) }
    static func count(_ v: Int) -> String { "\(v)" }
    static func count(_ v: UInt64) -> String { v.formatted() }
    /// Compact age string like "3h12m", "2d4h", "45s".
    static func age(_ date: Date?) -> String {
        guard let date else { return "—" }
        let s = max(0, Int(Date().timeIntervalSince(date)))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m\(s % 60)s" }
        if s < 86400 { return "\(s / 3600)h\((s % 3600) / 60)m" }
        return "\(s / 86400)d\((s % 86400) / 3600)h"
    }
}

/// Root relaunch via osascript administrator privileges.
enum RootAccess {
    static var isRoot: Bool { cp_is_root() != 0 }

    /// Relaunch current executable as root; caller should terminate.
    static func relaunchAsRoot() {
        let exe = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let script = "do shell script \"\\\"\(exe)\\\"\" with administrator privileges"
        let task = Process()
        task.launchPath = "/usr/bin/osascript"
        task.arguments = ["-e", script]
        task.launch()
        task.waitUntilExit()
        Task { @MainActor in NSApp.terminate(nil) }
    }
}

/// Shared app state: engine + latest snapshot + UI prefs.
@MainActor
final class AppState: ObservableObject {
    /// Shared engine so inspector cards can subscribe without their own sampler.
    nonisolated static let sharedEngine = TelemetryEngine()
    nonisolated static var sharedIsRoot: Bool { RootAccess.isRoot }

    let engine = AppState.sharedEngine
    @Published var state = TelemetryState()
    @Published var interval: TelemetryEngine.Interval = .oneSecond
    @Published var treeMode = true
    @Published var showTotalCPU = false
    @Published var searchText = ""
    @Published var collapsed: Set<pid_t> = []
    @Published var selectedPID: pid_t? = nil
    @Published var showHandleSearch = false
    @Published var openCards: [pid_t] = []
    /// User-visible table columns in display order (persisted in UserDefaults).
    @Published var visibleColumns: [ProcColumn] = [] {
        didSet {
            UserDefaults.standard.set(visibleColumns.map(\.rawValue), forKey: "visibleColumns")
        }
    }

    private var pollTask: Task<Void, Never>?

    init() {
        let saved = UserDefaults.standard.stringArray(forKey: "visibleColumns")
            .flatMap { $0.compactMap(ProcColumn.init(rawValue:)) }
        var cols = saved?.isEmpty == false ? saved! : ProcColumn.defaultVisible
        if !cols.contains(.name) { cols.insert(.name, at: 0) }
        if !cols.contains(.pid) { cols.insert(.pid, at: min(1, cols.count)) }
        visibleColumns = cols
        pollTask = Task { [weak self] in
            guard let self else { return }
            await engine.setInterval(.oneSecond)
            await engine.start()
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 400_000_000)
                tick += 1
                if tick % 10 == 0 { await engine.fillSigning(limit: 25) }
                let s = await engine.latest()
                await MainActor.run { self.state = s }
            }
        }
    }

    func setInterval(_ i: TelemetryEngine.Interval) {
        interval = i
        Task { await engine.setInterval(i) }
    }

    func kill(_ pid: pid_t, sig: Int32) {
        _ = ProcInfo.signal(pid, sig)
        refresh()
    }

    func killTree(_ pid: pid_t) {
        let recs = state.processes
        let desc = ProcessTree.descendants(of: pid, in: recs)
        for p in desc { _ = ProcInfo.signal(p, SIGKILL) }
        _ = ProcInfo.signal(pid, SIGKILL)
        refresh()
    }

    func setPriority(_ pid: pid_t, nice: Int32) {
        _ = ProcInfo.setPriority(pid, nice: nice)
    }

    func refresh() {
        Task {
            let s = await engine.sampleOnce()
            await MainActor.run { self.state = s }
        }
    }

    /// Move a column to `idx` in the array *excluding* the column itself
    /// (i.e., insertion index among the remaining columns).
    func moveColumn(_ col: ProcColumn, toIndex idx: Int) {
        guard visibleColumns.contains(col) else { return }
        var cols = visibleColumns.filter { $0 != col }
        cols.insert(col, at: min(max(idx, 0), cols.count))
        visibleColumns = cols
    }

    func openCard(_ pid: pid_t) {
        if !openCards.contains(pid) { openCards.append(pid) }
        CardWindowManager.shared.open(pid: pid, name: state.processes[pid]?.info.name ?? "pid \(pid)")
    }
}
