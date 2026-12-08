import NFSKit
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: Share?

    var body: some View {
        @Bindable var model = model
        Group {
            #if os(macOS)
            MacRoot(editing: $editing)
            #else
            TouchRoot(editing: $editing)
            #endif
        }
        .focusedSceneValue(\.newShare) { editing = Share() }
        .alert(model.alert ?? "", isPresented: Binding { model.alert != nil } set: { if !$0 { model.alert = nil } }) {
            Button("OK") {}
        }
        #if SCREENSHOTS && os(macOS)
        .task { await Screenshots.run() }
        #endif
        .task { if Demo.screen == "editor" { editing = Demo.shares[0] } }
    }
}

struct EmptyShares: View {
    let add: () -> Void
    @State private var level = Share()

    var body: some View {
        ZStack {
            LiquidTank(share: level, on: true).ignoresSafeArea()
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
    @State private var selection = Demo.shares.first { $0.name == Demo.screen }?.id

    private var selected: Share? { model.shares.first { $0.id == selection } ?? model.shares.first }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding { selected?.id } set: { selection = $0 }) {
                ForEach(model.shares) { SidebarRow(share: $0).tag($0.id) }
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 240)
            .safeAreaBar(edge: .bottom) {
                Button { editing = Share() } label: {
                    Label("Add Network Folder", systemImage: "plus").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass).controlSize(.large).padding(12)
            }
        } detail: {
            if let share = selected {
                ShareDetail(share: share, editing: $editing).id(share.id)
            } else {
                EmptyShares { editing = Share() }
            }
        }
        .sheet(item: $editing) { ShareEditor(share: $0).frame(width: 480, height: 520) }
    }
}

private struct SidebarRow: View {
    @Environment(AppModel.self) private var model
    let share: Share

    var body: some View {
        let status = model.status(share)
        HStack(spacing: 10) {
            LevelBadge(share: share, on: status.isOn)
            VStack(alignment: .leading, spacing: 1) {
                Text(share.name).fontWeight(.medium)
                Text(summary(share, status)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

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
                    LevelBadge(share: share, on: status.isOn)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(share.name).fontWeight(.medium)
                        Text(summary(share, status)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if status.isOn {
                        Button("Open in Finder", systemImage: "arrow.up.forward") { model.open(share) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                    MountToggle(share: share).controlSize(.small)
                }
            }
            Divider()
            HStack {
                Button("Open LiquidNFS") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
        }
        .padding(16).frame(width: 320)
    }
}
#else
private struct TouchRoot: View {
    @Environment(AppModel.self) private var model
    @Binding var editing: Share?
    @Namespace private var zoom
    @State private var path: [Share.ID] = Demo.screen == "detail" ? [Demo.shares[0].id] : []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if model.shares.isEmpty {
                    EmptyShares { editing = Share() }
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
                if !model.shares.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu("More", systemImage: "ellipsis") {
                            Button("Mount All", systemImage: "play") { model.setAll(true) }
                            Button("Unmount All", systemImage: "eject") { model.setAll(false) }
                        }
                    }
                    ToolbarSpacer(.flexible, placement: .bottomBar)
                    ToolbarItem(placement: .bottomBar) {
                        Button("Add Network Folder", systemImage: "plus") { editing = Share() }
                            .buttonStyle(.glassProminent)
                    }
                    .matchedTransitionSource(id: "add", in: zoom)
                }
            }
            .sheet(item: $editing) { share in
                ShareEditor(share: share)
                    .presentationDetents([.medium, .large])
                    .navigationTransition(.zoom(sourceID: "add", in: zoom))
            }
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 16)], spacing: 16) {
                ForEach(model.shares) { share in
                    NavigationLink(value: share.id) { ShareCard(share: share) }
                        .buttonStyle(.plain)
                        // Outside the link, so flipping the switch never opens the folder.
                        .overlay(alignment: .topTrailing) { MountToggle(share: share).padding(20) }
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
            Text(summary(share, status)).fontWeight(.semibold).contentTransition(.numericText())
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16).padding(.vertical, 10)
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
