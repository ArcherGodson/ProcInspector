import SwiftUI
import Combine
import ProcInspectorCore

/// Cmd+F "Find Handle or Dylib" sheet.
struct HandleSearchView: View {
    @ObservedObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [HandleSearch.Match] = []
    @State private var searching = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundColor(Theme.dim)
                TextField("filename, path, port, or .dylib", text: $query)
                    .textFieldStyle(.plain).font(Theme.mono(12)).foregroundColor(Theme.fg)
                    .onSubmit { run() }
                if searching { ProgressView().controlSize(.small) }
                Button("Search") { run() }.keyboardShortcut(.defaultAction)
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(10)
            Divider().overlay(Theme.grid)
            List(results) { m in
                HStack {
                    Text(m.processName).font(Theme.mono(11)).foregroundColor(Theme.fg).frame(width: 160, alignment: .leading)
                    Text("pid \(m.pid)").font(Theme.mono(10)).foregroundColor(Theme.dim).frame(width: 70, alignment: .leading)
                    Text("fd \(m.fd)").font(Theme.mono(10)).foregroundColor(Theme.dim).frame(width: 50, alignment: .leading)
                    Text(m.fdType.rawValue).font(Theme.mono(9)).foregroundColor(Theme.gpu).frame(width: 70, alignment: .leading)
                    Text(m.detail).font(Theme.mono(10)).foregroundColor(Theme.memory)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Kill") { _ = ProcInfo.signal(m.pid, SIGKILL); run() }
                        .font(Theme.mono(9))
                    Button("Inspect") { app.openCard(m.pid); dismiss() }
                        .font(Theme.mono(9))
                }
                .listRowBackground(Theme.bg)
            }
            .scrollContentBackground(.hidden)
            Divider().overlay(Theme.grid)
            Text("\(results.count) matches").font(Theme.mono(9)).foregroundColor(Theme.dim)
                .frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
        .frame(width: 780, height: 480)
        .background(Theme.bg)
    }

    private func run() {
        let q = query
        guard !q.isEmpty else { return }
        searching = true
        Task {
            let r = await HandleSearch.search(q, in: app.state)
            await MainActor.run { results = r; searching = false }
        }
    }
}
