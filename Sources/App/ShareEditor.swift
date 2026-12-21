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
    /// As typed, so a value on its way to a valid one isn't dropped mid-word.
    @ViewState private var tuning: [LibnfsOption: String]
    @ViewState private var tuningShown: Bool

    init(share: Share) {
        var share = share
        if share.name == share.defaultName { share.name = "" } // the default, not typed: let it follow the address
        let tuning = LibnfsOption.parse(share.libnfs)
        _share = ViewState(initialValue: share)
        _tuning = ViewState(initialValue: tuning)
        _tuningShown = ViewState(initialValue: !tuning.isEmpty)
    }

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
            copy.name = !name.isEmpty && paths.count == 1 ? name : copy.defaultName
            copy.libnfs = LibnfsOption.format(tuning)
            return copy
        }
    }
    private var tuningValid: Bool { tuning.allSatisfy { $0.key.isValid($0.value) } }
    private var canSave: Bool { !host.isEmpty && !results.isEmpty && tuningValid }

    var body: some View {
        NavigationStack {
            Form {
                if ticked.count < 2 {
                    Section {
                        // The prompt shows the name it gets when left empty, which follows the address.
                        labeled("Name", TextField("Name", text: $share.name, prompt: Text(verbatim: results.first?.defaultName ?? String(localized: "Optional"))))
                    } footer: {
                        Text("How the folder is called here and in \(filesApp). Leave it empty to name it after the shared folder.")
                    }
                }
                Section {
                    labeled("Address", TextField("Address", text: $share.host, prompt: Text(verbatim: "nas.local"))
                        .autocorrectionDisabled()
                    #if os(iOS)
                        .textInputAutocapitalization(.never).keyboardType(.URL)
                    #endif
                    )
                    if isNew, searching || !found.isEmpty { exports }
                    if ticked.isEmpty {
                        labeled("Shared path", TextField("Shared path", text: $share.export, prompt: Text(verbatim: "/volume1/media"))
                            .autocorrectionDisabled()
                        #if os(iOS)
                            .textInputAutocapitalization(.never)
                        #endif
                        )
                    }
                } header: {
                    Text("Server")
                } footer: {
                    Text("The name or IP address of your NAS, and the path of the folder it shares over NFS.")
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
                    Toggle(isOn: $share.readOnly) {
                        Text("Read only")
                        Text("Files can be opened and copied, but not changed, added or deleted.")
                    }
                    Toggle(isOn: $share.showsThumbnails) {
                        Text("Show previews")
                        Text("Pictures of photos, videos, songs and PDFs instead of plain icons. Turn off on slow connections.")
                    }
                    Picker(selection: $share.version) {
                        Text("Automatic").tag(NFSVersion.auto)
                        Text(verbatim: "NFSv4").tag(NFSVersion.v4)
                        Text(verbatim: "NFSv3").tag(NFSVersion.v3)
                    } label: {
                        Text("Protocol")
                        Text("The NFS version to speak. Automatic tries NFSv4, then NFSv3.")
                    }
                    number("Port", "Where the server listens for NFS. Empty asks the server; most use 2049.",
                           Binding { share.port == 0 ? nil : share.port } set: { share.port = min(max($0 ?? 0, 0), 65535) })
                    #if os(iOS)
                    number("User ID (UID)", "Who the server thinks you are. Set it to the owner of the files on the NAS if you get “permission denied”.", $share.uid)
                    number("Group ID (GID)", "The group the server thinks you belong to, for files shared with a group.", $share.gid)
                    #endif
                }
                Section {
                    // A value libnfs would refuse keeps the group open, so what blocks Save stays in sight.
                    DisclosureGroup("libnfs Tuning", isExpanded: Binding { tuningShown || !tuningValid } set: { tuningShown = $0 }) {
                        ForEach(LibnfsOption.allCases, id: \.self, content: tuningRow)
                        Button("Reset All") { tuning = [:] }.disabled(tuning.isEmpty)
                    }
                } footer: {
                    #if os(macOS)
                    Text("Passed straight to libnfs when LiquidNFS browses the folder; the Finder uses the Mac's own NFS client. An empty field keeps the default shown in it.")
                    #else
                    Text("Passed straight to libnfs. An empty field keeps the default shown in it.")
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

    private func tuningRow(_ option: LibnfsOption) -> some View {
        let value = tuning[option] ?? ""
        let valid = option.isValid(value)
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(verbatim: option.rawValue).monospaced().foregroundStyle(valid ? Color.primary : .red)
                Spacer()
                TextField(option.rawValue, text: Binding { value } set: { tuning[option] = $0.isEmpty ? nil : $0 },
                          prompt: Text(verbatim: option.defaultValue))
                    .labelsHidden().monospacedDigit().multilineTextAlignment(.trailing).frame(maxWidth: 110)
                #if os(iOS)
                    .keyboardType(.numberPad)
                #endif
                Button("Reset \(option.rawValue)", systemImage: "arrow.counterclockwise") { tuning[option] = nil }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(value.isEmpty)
            }
            Text(about(option)).font(.footnote).foregroundStyle(valid ? Color.secondary : .red)
        }
    }

    private func about(_ option: LibnfsOption) -> LocalizedStringKey {
        switch option {
        case .timeo: "How long to wait for the server, in tenths of a second. At least 100."
        case .retrans: "Retries before a call gives up."
        case .autoreconnect: "Reconnect attempts after the connection drops."
        case .dircache: "Cache folder listings: 1 on, 0 off."
        case .rsize: "Largest read, in bytes, on NFSv3; the server can lower it. NFSv4 uses the server's."
        case .wsize: "Largest write, in bytes, on NFSv3; the server can lower it. NFSv4 uses the server's."
        case .readdirBuffer: "Bytes asked for in each folder listing request."
        }
    }

    private func number(_ title: LocalizedStringKey, _ about: LocalizedStringKey, _ value: Binding<Int?>) -> some View {
        LabeledContent {
            TextField(title, value: value, format: .number.grouping(.never), prompt: Text("Automatic"))
                .labelsHidden().multilineTextAlignment(.trailing)
            #if os(iOS)
                .keyboardType(.numberPad)
            #endif
        } label: {
            Text(title)
            Text(about)
        }
    }

    /// The title stays beside the field once it's filled, where a bare TextField on iOS would show only the value.
    private func labeled(_ title: LocalizedStringKey, _ field: some View) -> some View {
        LabeledContent(title) { field.labelsHidden().multilineTextAlignment(.trailing) }
    }

    private var filesApp: String {
        #if os(macOS)
        String(localized: "the Finder")
        #else
        String(localized: "Files")
        #endif
    }

    private func search() async {
        found = []
        ticked = []
        searching = false // the search this one replaces left it on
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
            let result: Test
            do {
                let client = try await NFSClient.connect(to: target)
                _ = try await client.list("/")
                result = .ok(String(localized: "Connected with NFSv\(client.majorVersion)"))
            } catch { result = .failed(error.localizedDescription, (error as? LocalizedError)?.recoverySuggestion) }
            if results.first == target { test = result } // or it was edited meanwhile
        }
    }
}
