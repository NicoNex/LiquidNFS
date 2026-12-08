import NFSKit
import SwiftUI

struct ShareEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @ViewState var share: Share
    @ViewState private var found: [String] = []
    @ViewState private var searching = false
    @ViewState private var ticked: Set<String> = []
    @ViewState private var test: Test?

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
                #if os(macOS)
                if test != nil { Section { testResult } }
                #else
                Section {
                    Button("Test Connection", systemImage: "bolt.horizontal", action: runTest).disabled(!canSave || test == .running)
                    testResult
                }
                #endif
                Section("Advanced") {
                    Toggle("Read only", isOn: $share.readOnly)
                    Toggle("Show previews", isOn: $share.showsThumbnails)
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
            #if os(macOS)
            // A Mac sheet's own toolbar draws flat buttons: these bars float on glass over the form instead.
            .scrollContentBackground(.hidden)
            .safeAreaBar(edge: .top) {
                Text(title).font(.title2.bold()).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 6)
            }
            .safeAreaBar(edge: .bottom) {
                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 12) {
                        Button("Test Connection", systemImage: "bolt.horizontal.fill", action: runTest).buttonStyle(.glass).disabled(!canSave || test == .running)
                        Spacer()
                        Button("Cancel", role: .cancel) { dismiss() }.buttonStyle(.glass).keyboardShortcut(.cancelAction)
                        Button("Save", action: save).buttonStyle(.glassProminent).keyboardShortcut(.defaultAction).disabled(!canSave)
                    }
                }
                .controlSize(.extraLarge).buttonBorderShape(.capsule).padding(20)
            }
            .scrollEdgeEffectStyle(.soft, for: .vertical)
            #else
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", role: .confirm, action: save).disabled(!canSave) }
            }
            #endif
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

    @ViewBuilder private var testResult: some View {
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

    private var title: LocalizedStringKey { isNew ? "Add Network Folder" : "Edit Network Folder" }

    private func save() {
        var results = results
        for i in results.indices.dropFirst() { results[i].id = UUID() }
        dismiss()
        Task { [results] in for share in results { await model.save(share) } }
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
