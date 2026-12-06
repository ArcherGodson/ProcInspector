import SwiftUI
import Combine
import ProcInspectorCore
import CProcInspector

struct HeaderStrip: View {
    let state: TelemetryState

    var body: some View {
        let h = state.globalHistory
        HStack(spacing: 14) {
            metric("CPU", value: Fmt.pct(state.globalCPU),
                   spark: Sparkline(valuesA: h.map(\.cpuUser), valuesB: h.map(\.cpuSystem),
                                    colorA: Theme.cpuUser, colorB: Theme.cpuKernel, maxValue: 100),
                   color: Theme.fg)
            metric("MEM", value: "\(Fmt.bytes(state.memoryUsed))/\(Fmt.bytes(state.memoryTotal))",
                   spark: Sparkline(valuesA: h.map { Double($0.memUsed) / Double(max($0.memTotal,1)) },
                                    colorA: Theme.memory, maxValue: 1),
                   color: Theme.memory)
            metric("DISK", value: "↓\(Fmt.rate(state.diskReadBps)) ↑\(Fmt.rate(state.diskWriteBps))",
                   spark: Sparkline(valuesA: h.map { $0.diskReadBps + $0.diskWriteBps },
                                    colorA: Theme.disk, maxValue: nil),
                   color: Theme.disk)
            metric("NET", value: "↓\(Fmt.rate(state.netRxBps)) ↑\(Fmt.rate(state.netTxBps))",
                   spark: Sparkline(valuesA: h.map { $0.netRxBps + $0.netTxBps },
                                    colorA: Theme.network, maxValue: nil),
                   color: Theme.network)
            metric("GPU", value: Fmt.pct(state.gpuUtil),
                   spark: Sparkline(valuesA: h.map(\.gpuUtil), colorA: Theme.gpu, maxValue: 100),
                   color: Theme.gpu)
            Spacer()
            Text("\(state.processes.count) procs")
                .font(Theme.mono(10)).foregroundColor(Theme.dim)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Theme.panel)
    }

    private func metric(_ label: String, value: String, spark: Sparkline, color: Color) -> some View {
        HStack(spacing: 5) {
            Text(label).font(Theme.mono(9)).foregroundColor(Theme.dim).frame(width: 34, alignment: .leading)
            spark.frame(width: 72, height: 16)
            Text(value).font(Theme.mono(9)).foregroundColor(color).frame(minWidth: 110, alignment: .trailing)
        }
    }
}

struct MainWindowView: View {
    @StateObject private var app = AppState()
    @State private var showFind = false

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            HeaderStrip(state: app.state)
            Divider().overlay(Theme.grid)
            ProcessTableView(app: app)
        }
        .frame(minWidth: 1100, minHeight: 640)
        .background(Theme.bg)
        .sheet(isPresented: $showFind) {
            HandleSearchView(app: app)
        }
        .onAppear {
            // prefetch signing lazily happens in rows via signing cache on demand
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Text("PROCESS INSPECTOR")
                .font(Theme.mono(11)).foregroundColor(Theme.fg)
            if app.state.isElevated {
                Text("[ROOT]").font(Theme.mono(10)).foregroundColor(Theme.cpuKernel)
                    .padding(.horizontal, 4).overlay(Rectangle().stroke(Theme.cpuKernel, lineWidth: 0.5))
            }
            Spacer()

            // interval picker
            Picker("", selection: Binding(get: { app.interval }, set: { app.setInterval($0) })) {
                ForEach([TelemetryEngine.Interval.halfSecond, .oneSecond, .twoSeconds, .fiveSeconds, .paused], id: \.label) { i in
                    Text(i.label).tag(i)
                }
            }
            .pickerStyle(.menu).labelsHidden().frame(width: 80)

            Toggle("Total CPU", isOn: $app.showTotalCPU)
                .toggleStyle(.checkbox).font(Theme.mono(9)).foregroundColor(Theme.dim)

            Toggle("Tree", isOn: $app.treeMode)
                .toggleStyle(.checkbox).font(Theme.mono(9)).foregroundColor(Theme.dim)

            Menu("Columns") {
                ForEach(ProcColumn.allCases.filter { !$0.mandatory }) { col in
                    Toggle(col.title, isOn: Binding(
                        get: { app.visibleColumns.contains(col) },
                        set: { on in
                            if on { app.visibleColumns.append(col) }
                            else { app.visibleColumns.removeAll { $0 == col } }
                        }))
                }
            }
            .font(Theme.mono(9)).foregroundColor(Theme.dim)
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Show/hide table columns")

            Button { showFind = true } label: {
                Label("Find", systemImage: "magnifyingglass")
            }
            .keyboardShortcut("f", modifiers: .command)
            .help("Find handle or dylib (Cmd+F)")

            if !RootAccess.isRoot {
                Button("Relaunch as Root") { RootAccess.relaunchAsRoot() }
                    .buttonStyle(.borderedProminent).tint(Theme.cpuKernel)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Theme.panel)
    }
}
