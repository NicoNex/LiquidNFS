import NFSKit
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @ViewState private var editing: Share?

    var body: some View {
        @Bindable var model = model
        Group {
            #if os(macOS)
            MacRoot(editing: $editing)
            #else
            TouchRoot(editing: $editing)
            #endif
        }
        .environment(\.liquidBehindSheet, editing != nil)
        .safeAreaInset(edge: .bottom, spacing: 0) { TransferBar() }
        .focusedSceneValue(\.newShare) { $editing.addNew() }
        .alert(model.alert ?? "", isPresented: Binding { model.alert != nil } set: { if !$0 { model.alert = nil } }) {
            Button("OK") {}
        }
        #if SCREENSHOTS && os(macOS)
        .task { await Screenshots.run() }
        #endif
        .task { if Demo.screen == "editor" { editing = Demo.shares[0] } }
    }
}

private extension Binding<Share?> {
    /// Keeps the share being edited: a second tap while the sheet comes up would present a new one over it.
    func addNew() { wrappedValue = wrappedValue ?? Share() }
}

struct EmptyShares: View {
    let add: () -> Void
    @ViewState private var sample = Share()

    var body: some View {
        ZStack {
            LiquidTank(share: sample, on: true).ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: "drop.fill").font(.system(size: 54)).symbolEffect(.breathe)
                    .accessibilityHidden(true)
                Text("No network folders yet").font(.largeTitle.bold())
                Text("Add a folder your NAS or server shares over NFS, and use it like any other disk.")
                    .multilineTextAlignment(.center).frame(maxWidth: 360)
                Button("Add Network Folder", action: add).buttonStyle(.glass(.clear)).controlSize(.extraLarge).padding(.top, 8)
            }
            .foregroundStyle(.white).padding(30)
        }
    }
}

#if os(macOS)
private struct MacRoot: View {
    @Environment(AppModel.self) private var model
    @Binding var editing: Share?
    @ViewState private var selection: Set<Share.ID> = Set(Demo.shares.filter { $0.name == Demo.screen }.map(\.id))
    @ViewState private var removing: Set<Share.ID> = []

    private var selected: Share? { model.shares.first { selection.contains($0.id) } ?? model.shares.first }
    /// What the sidebar highlights: the picked shares still there, or else the one on show.
    private var highlighted: Set<Share.ID> {
        let live = selection.filter { id in model.shares.contains { $0.id == id } }
        return live.isEmpty ? selected.map { [$0.id] } ?? [] : live
    }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding { highlighted } set: { selection = $0 }) {
                ForEach(model.shares) { ShareLabel(share: $0, status: model.status($0)).padding(.vertical, 4).tag($0.id) }
            }
            .contextMenu(forSelectionType: Share.ID.self) { ids in
                Button("Remove", systemImage: "trash", role: .destructive) { removing = ids }
                    .disabled(ids.isEmpty)
            }
            .onDeleteCommand { removing = highlighted }
            .modifier(RemoveSharesDialog(ids: $removing))
            .navigationSplitViewColumnWidth(min: 210, ideal: 240)
            .safeAreaBar(edge: .bottom) {
                Button { $editing.addNew() } label: {
                    Label("Add Network Folder", systemImage: "plus").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass).controlSize(.large).padding(12)
            }
        } detail: {
            if let share = selected {
                ShareDetail(share: share, editing: $editing).id(share.id)
            } else {
                EmptyShares { $editing.addNew() }
            }
        }
        .sheet(item: $editing) { ShareEditor(share: $0).frame(width: 520, height: 560) }
        .alert("Force “\(model.stuck.map(\.name).formatted())” to reconnect?", isPresented: Binding { !model.stuck.isEmpty } set: { if !$0 { model.stuck = [] } },
               presenting: model.stuck) { shares in
            Button("Force Reconnect", role: .destructive) { model.forceReconnect(shares) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It got stuck while the Mac slept, and no file on it opens any more. Changes other apps haven't finished saving to it will be lost.")
        }
        #if SCREENSHOTS
        .onReceive(NotificationCenter.default.publisher(for: Screenshots.show)) { selection = ($0.object as? Share.ID).map { [$0] } ?? [] }
        #endif
    }
}

private struct ShareLabel: View {
    let share: Share
    let status: AppModel.Status

    var body: some View {
        HStack(spacing: 10) {
            LevelBadge(share: share, on: status.isOn)
            VStack(alignment: .leading, spacing: 1) {
                Text(share.name).fontWeight(.medium)
                Text(summary(share, status)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    private func openMain() {
        openWindow(id: "main")
        NSApp.activate()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Network Folders").font(.headline)
                Spacer()
                Button(model.allOn ? "Unmount All" : "Mount All") { model.setAll(!model.allOn) }
                    .buttonStyle(.glass).disabled(model.shares.isEmpty)
            }
            ForEach(model.shares) { share in
                let status = model.status(share)
                HStack(spacing: 10) {
                    ShareLabel(share: share, status: status)
                    Spacer()
                    if status.isOn {
                        Button("Open in Finder", systemImage: "arrow.up.forward") { model.open(share) }
                            .labelStyle(.iconOnly).buttonStyle(.glass).buttonBorderShape(.circle)
                    }
                    MountToggle(share: share).controlSize(.small)
                }
            }
            Divider()
            HStack {
                Button("Open LiquidNFS", action: openMain)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.glass)
        }
        .padding(16).frame(width: 320)
        // Only the main window shows these.
        .onChange(of: model.alert != nil || !model.stuck.isEmpty, initial: true) { if $1 { openMain() } }
    }
}
#else
private struct TouchRoot: View {
    @Environment(AppModel.self) private var model
    @Binding var editing: Share?
    @Namespace private var zoom
    /// Shares are pushed by id and folders by path, so it has to hold both.
    @ViewState private var path = Demo.screen == "detail" ? NavigationPath([Demo.shares[0].id]) : NavigationPath()
    @ViewState private var selecting = false
    @ViewState private var selected: Set<Share.ID> = []
    @ViewState private var removing: Set<Share.ID> = []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if model.shares.isEmpty {
                    EmptyShares { $editing.addNew() }
                } else {
                    grid
                }
            }
            .navigationTitle(model.shares.isEmpty ? "" : "Folders")
            .navigationDestination(for: Share.ID.self) { id in
                if let share = model.shares.first(where: { $0.id == id }) {
                    ShareDetail(share: share, editing: $editing)
                        .navigationTransition(.zoom(sourceID: id, in: zoom))
                }
            }
            .toolbar {
                if selecting {
                    ToolbarItemGroup(placement: .bottomBar) {
                        let all = selected.count == model.shares.count
                        Button(all ? "Deselect All" : "Select All") { selected = all ? [] : Set(model.shares.map(\.id)) }
                        Spacer()
                        Button("Remove", systemImage: "trash", role: .destructive) { removing = selected }
                            .disabled(selected.isEmpty)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done", systemImage: "checkmark") { withAnimation(.smooth) { selecting = false } }.buttonStyle(.glassProminent)
                    }
                } else if !model.shares.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Select", systemImage: "checkmark.circle") { selected = []; withAnimation(.smooth) { selecting = true } }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu("More", systemImage: "ellipsis") {
                            Button("Mount All", systemImage: "play") { model.setAll(true) }
                            Button("Unmount All", systemImage: "eject") { model.setAll(false) }
                        }
                    }
                    ToolbarSpacer(.flexible, placement: .bottomBar)
                    ToolbarItem(placement: .bottomBar) {
                        Button("Add Network Folder", systemImage: "plus") { $editing.addNew() }
                            .buttonStyle(.glassProminent)
                    }
                }
            }
            .modifier(RemoveSharesDialog(ids: $removing) { selecting = false })
            .sheet(item: $editing) { share in
                // No zoom out of the + button: on iPad the morph came up late, sometimes stalled halfway, and looked different
                // each time. Just short of .large, because a sheet at full height loses its glass and turns solid.
                ShareEditor(share: share)
                    .presentationDetents([.medium, .fraction(0.94)])
                    // Scrolling moves the form, not the sheet.
                    .presentationContentInteraction(.scrolls)
            }
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 16)], spacing: 16) {
                ForEach(model.shares) { share in
                    let isSelected = selecting && selected.contains(share.id)
                    // One button for both modes: a new card would fill its liquid from empty again.
                    Button { if selecting { selected.formSymmetricDifference([share.id]) } else { path.append(share.id) } } label: { ShareCard(share: share) }
                        // Outside the button, so flipping the switch never opens the folder.
                        .overlay(alignment: .topTrailing) {
                            Group {
                                if selecting { SelectionCheck(selected: isSelected, hue: share.hue, onGlass: true).font(.title) } else { MountToggle(share: share) }
                            }
                            .padding(20)
                        }
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .buttonStyle(.plain)
                        .matchedTransitionSource(id: share.id, in: zoom)
                        .scrollTransition { content, phase in
                            content.scaleEffect(phase.isIdentity ? 1 : 0.94).opacity(phase.isIdentity ? 1 : 0.7)
                        }
                        .contextMenu {
                            Button("Edit", systemImage: "pencil") { editing = share }
                        }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 24)
        }
    }
}

private struct ShareCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var width
    let share: Share

    var body: some View {
        let status = model.status(share)
        VStack(alignment: .leading, spacing: 4) {
            Text(share.name).font(.title2.bold()).padding(.trailing, 80)
            Spacer()
            StatusPill(share: share, status: status)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .frame(minHeight: width == .regular ? 380 : 190)
        .background { LiquidTank(share: share, on: status.isOn, headroom: 64) }
        .clipShape(.rect(cornerRadius: 34, style: .continuous))
        .contentShape(.rect(cornerRadius: 34))
        .accessibilityElement(children: .combine)
    }
}
#endif

// MARK: Pieces both platforms share

func summary(_ share: Share, _ status: AppModel.Status) -> String {
    switch status {
    case .off: String(localized: "Not mounted")
    case .connecting: String(localized: "Connecting…")
    case .failed(let message, _): message
    case .on(let version): share.capacity.map { String(localized: "\($0.free.formatted(.byteCount(style: .file))) free") } ?? version
    }
}

/// Asks before taking `shares` out of the app, then unmounts and forgets them; their files stay on the server.
struct RemoveSharesDialog: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var ids: Set<Share.ID>
    var done: () -> Void = {}

    func body(content: Content) -> some View {
        let shares = model.shares.filter { ids.contains($0.id) }
        return content.confirmationDialog(
            shares.count == 1 ? Text("Remove “\(shares[0].name)”?") : Text("Remove \(shares.count) folders?"),
            isPresented: Binding { !shares.isEmpty } set: { if !$0 { ids = [] } }
        ) {
            Button("Remove", role: .destructive) {
                Task { if await model.delete(shares) { done() } }
            }
        } message: {
            Text("Files on the server are not touched.")
        }
    }
}

struct MountToggle: View {
    @Environment(AppModel.self) private var model
    let share: Share

    var body: some View {
        Toggle("Mount \(share.name)", isOn: Binding { share.mounted } set: { model.setMounted($0, share) })
            .labelsHidden().toggleStyle(.switch).tint(.green)
            .disabled(model.status(share) == .connecting)
            .sensoryFeedback(.impact, trigger: share.mounted)
    }
}

/// A glass lens over the liquid: the waves refract through it.
struct StatusPill: View {
    let share: Share
    let status: AppModel.Status

    var body: some View {
        HStack(spacing: 8) {
            switch status {
            case .connecting: ProgressView().controlSize(.small).tint(.white)
            case .failed: Image(systemName: "exclamationmark.triangle.fill").symbolEffect(.bounce, value: status)
            case .off: Image(systemName: "moon.zzz.fill")
            case .on: Image(systemName: "drop.fill").symbolEffect(.bounce, value: status)
            }
            Text(summary(share, status)).contentTransition(.numericText())
        }
        .foregroundStyle(.white)
        .droplet()
        .glassEffect(.clear.tint(.black.opacity(0.22)).interactive(), in: .capsule)
    }
}

/// Sidebar icon: the share's own little glass, filled to its level.
struct LevelBadge: View {
    let share: Share
    let on: Bool

    var body: some View {
        GeometryReader { box in
            share.hue.deepColor.overlay(alignment: .bottom) {
                LinearGradient(colors: [share.hue.brightColor, share.hue.bodyColor], startPoint: .top, endPoint: .bottom)
                    .frame(height: box.size.height * max(0.1, share.capacity?.fraction ?? 0.3))
            }
        }
        .frame(width: 30, height: 30)
        .clipShape(.rect(cornerRadius: 9, style: .continuous))
        .saturation(on ? 1 : 0.2).opacity(on ? 1 : 0.6)
        .accessibilityHidden(true)
    }
}

private struct NewShareKey: FocusedValueKey { typealias Value = () -> Void }
extension FocusedValues {
    var newShare: (() -> Void)? {
        get { self[NewShareKey.self] }
        set { self[NewShareKey.self] = newValue }
    }
}

struct NewShareButton: View {
    @FocusedValue(\.newShare) private var newShare
    var body: some View {
        Button("Add Network Folder") { newShare?() }.keyboardShortcut("n").disabled(newShare == nil)
    }
}
