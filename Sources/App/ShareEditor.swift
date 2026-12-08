import NFSKit
import SwiftUI

struct ShareEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State var share: Share
    @State private var found: [String] = []
    @State private var searching = false
    @State private var ticked: Set<String> = []
    @State private var test: Test?

    private enum Test: Equatable { case running, ok(String), failed(String, String?) }

    private var isNew: Bool { !model.shares.contains { $0.id == share.id } }
    private var host: String { share.host.trimmingCharacters(in: .whitespaces) }
    /// What saving will add: the ticked exports, or the one typed by hand.
    private var results: [Share] {
        let paths = isNew && !ticked.isEmpty ? ticked.sorted() : [share.export.trimmingCharacters(in: .whitespaces)]
        return paths.filter { !$0.isEmpty }.map { path in
            var copy = share
            copy.host = host
            copy.export = path.hasPrefix("/") ? path : "/" + path
            let name = share.name.trimmingCharacters(in: .whitespaces)
            let last = (copy.export as NSString).lastPathComponent
            copy.name = !name.isEmpty && paths.count == 1 ? name : (last == "/" ? host : last)
            return copy
        }
    }
    private var canSave: Bool { !host.isEmpty && !results.isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section("Server") {
                    TextField("Address", text: $share.host, prompt: Text(verbatim: "nas.local"))
                        .autocorrectionDisabled()
                    #if os(iOS)
                        .textInputAutocapitalization(.never).keyboardType(.URL)
                    #endif
                    if isNew, searching || !found.isEmpty { exports }
                    if ticked.isEmpty {
                        TextField("Shared path", text: $share.export, prompt: Text(verbatim: "/volume1/media"))
                            .autocorrectionDisabled()
                        #if os(iOS)
                            .textInputAutocapitalization(.never)
                        #endif
                    }
                    if ticked.count < 2 { TextField("Name", text: $share.name, prompt: Text("Optional")) }
                }
                Section { testRow }
                Section("Advanced") {
                    Toggle("Read only", isOn: $share.readOnly)
                    Picker("Protocol", selection: $share.version) {
                        Text("Automatic").tag(NFSVersion.auto)
                        Text(verbatim: "NFSv4").tag(NFSVersion.v4)
                        Text(verbatim: "NFSv3").tag(NFSVersion.v3)
                    }
                    number("Port", Binding { share.port == 0 ? nil : share.port } set: { share.port = min(max($0 ?? 0, 0), 65535) })
                    #if os(iOS)
                    number("User ID (UID)", $share.uid)
                    number("Group ID (GID)", $share.gid)
                    #endif
                }
            }
            .formStyle(.grouped)
            .animation(.smooth, value: found)
            .animation(.smooth, value: test)
            .navigationTitle(isNew ? "Add Network Folder" : "Edit Network Folder")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", role: .confirm) {
                        var results = results
                        for i in results.indices.dropFirst() { results[i].id = UUID() }
                        dismiss()
                        Task { [results] in for share in results { await model.save(share) } }
                    }
                    .disabled(!canSave)
                }
            }
        }
        .task(id: "\(host):\(share.port)") { await search() }
        .onChange(of: results) { test = nil }
    }

    @ViewBuilder private var exports: some View {
        if searching {
            HStack { ProgressView().controlSize(.small); Text("Looking for shares…").foregroundStyle(.secondary) }
        }
        ForEach(found, id: \.self) { path in
            Button { if ticked.remove(path) == nil { ticked.insert(path) } } label: {
                HStack {
                    Text(verbatim: path)
                    Spacer()
                    Image(systemName: ticked.contains(path) ? "checkmark.circle.fill" : "circle")
                        .contentTransition(.symbolEffect(.replace)).foregroundStyle(ticked.contains(path) ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(ticked.contains(path) ? .isSelected : [])
        }
    }

    @ViewBuilder private var testRow: some View {
        Button("Test Connection", systemImage: "bolt.horizontal") { runTest() }.disabled(!canSave || test == .running)
        switch test {
        case .running: HStack { ProgressView().controlSize(.small); Text("Connecting…") }
        case .ok(let text): Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed(let text, let hint):
            VStack(alignment: .leading, spacing: 4) {
                Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                if let hint { Text(hint).font(.callout).foregroundStyle(.secondary) }
            }
        case nil: EmptyView()
        }
    }

    private func number(_ title: LocalizedStringKey, _ value: Binding<Int?>) -> some View {
        TextField(title, value: value, format: .number.grouping(.never), prompt: Text("Automatic"))
        #if os(iOS)
            .keyboardType(.numberPad)
        #endif
    }

    private func search() async {
        found = []
        ticked = []
        guard isNew, host.count > 2, !Demo.isOn else { return }
        try? await Task.sleep(for: .milliseconds(700)) // until typing pauses
        guard !Task.isCancelled else { return }
        searching = true
        let paths = await NFSClient.exports(host: host, port: share.mountPort)
        guard !Task.isCancelled else { return }
        (searching, found) = (false, paths)
    }

    private func runTest() {
        guard let target = results.first else { return }
        test = .running
        Task {
            do {
                let client = try await NFSClient.connect(to: target)
                _ = try await client.list("/")
                test = .ok(String(localized: "Connected with NFSv\(client.majorVersion)"))
            } catch { test = .failed(error.localizedDescription, (error as? LocalizedError)?.recoverySuggestion) }
        }
    }
}
