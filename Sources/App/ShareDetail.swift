import NFSKit
import SwiftUI

struct ShareDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let share: Share
    @Binding var editing: Share?
    @ViewState private var confirmingDelete = false
    @ViewState private var folders: [String] = []
    @ViewState private var barHeight: CGFloat = 46

    var body: some View {
        #if os(macOS)
        NavigationStack(path: $folders) { page.navigationDestination(for: String.self) { FolderPage(share: share, path: $0) } }
        #else
        page.navigationDestination(for: String.self) { FolderPage(share: share, path: $0) }
        #endif
    }

    private var page: some View {
        let status = model.status(share)
        return ScrollView {
            VStack(spacing: 0) {
                ShareHero(share: share, status: status, barHeight: barHeight, editing: $editing)
                Group { if status.isOn {
                    FileList(share: share, path: "/").padding(.horizontal, 20).padding(.vertical, 16)
                } else if case .failed(_, let hint?) = status {
                    Text(hint).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420).padding(32)
                } else if status == .off {
                    ContentUnavailableView("Folder is off", systemImage: "moon.zzz", description: Text("Turn it on to see its files.")).padding(.vertical, 30)
                } else { ProgressView().padding(40) } }
                .frame(maxWidth: .infinity, minHeight: 120, alignment: .top)
                .background(.background, in: .rect(topLeadingRadius: 28, topTrailingRadius: 28, style: .continuous))
                .padding(.top, -28)
            }
        }
        // Pulling down past the top shows this above the tank, so it continues the tank instead of a black band.
        .background(alignment: .top) { share.hue.deepColor.frame(height: 440) }
        .background(.background)
        .ignoresSafeArea(edges: .top)
        // The hero runs under the bars, so its content starts below them by hand.
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { barHeight = $0 }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .navigationTitle(share.name)
        #if os(iOS)
        .toolbarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .title) { EmptyView() } }
        #else
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        #endif
        .toolbar {
            #if os(macOS)
            ToolbarSpacer(.flexible)
            #endif
            ToolbarItem(placement: .primaryAction) {
                Menu("More", systemImage: "ellipsis") {
                    Button("Edit", systemImage: "pencil") { editing = share }
                    Button("Remove", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                }
            }
        }
        .confirmationDialog("Remove “\(share.name)”?", isPresented: $confirmingDelete) {
            Button("Remove", role: .destructive) {
                Task {
                    await model.delete(share)
                    #if os(iOS)
                    dismiss()
                    #endif
                }
            }
        } message: {
            Text("Files on the server are not touched.")
        }
    }
}

private struct ShareHero: View {
    @Environment(AppModel.self) private var model
    @Namespace private var glass
    let share: Share
    let status: AppModel.Status
    let barHeight: CGFloat
    @Binding var editing: Share?

    var body: some View {
        LiquidTank(share: share, on: status.isOn, headroom: 150)
            .frame(height: 440)
            .backgroundExtensionEffect()
            .overlay { content.padding(26).padding(.bottom, 28) }
    }

    private var content: some View {
        VStack(alignment: .leading) {
            Spacer().frame(height: barHeight)
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(share.name).font(.largeTitle.bold()).fontWidth(.expanded)
                    Text(verbatim: share.address).opacity(0.85).textSelection(.enabled)
                }
                Spacer()
                MountToggle(share: share).controlSize(.large)
            }
            Spacer()
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom) { space; Spacer(minLength: 20); actions }
                VStack(alignment: .leading, spacing: 16) { space; actions }
            }
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder private var space: some View {
        if let capacity = share.capacity, status.isOn, case .on(let version) = status {
            VStack(alignment: .leading, spacing: 0) {
                Text(capacity.used.formatted(.byteCount(style: .file)))
                    .font(.system(size: 54, weight: .bold, design: .rounded)).contentTransition(.numericText())
                Text("used of \(capacity.total.formatted(.byteCount(style: .file))) · \(version)")
            }
        }
    }

    /// Droplets: the actions flow out of the status pill when the share comes on, and back in when it goes.
    private var actions: some View {
        // Closer than the gap between them, so they only touch while one flows out of the other.
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 12) {
                StatusPill(share: share, status: status).glassEffectID("status", in: glass)
                if status.isOn {
                    #if os(macOS)
                    action("Open in Finder", "folder.fill") { model.open(share) }
                    #else
                    action("Open in Files", "folder.fill") { model.open(share) }
                    #endif
                } else if case .failed = status {
                    action("Try Again", "arrow.clockwise") { model.setMounted(true, share) }
                }
            }
        }
    }

    private func action(_ title: LocalizedStringKey, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Label(title, systemImage: symbol).droplet() }
            .buttonStyle(.plain)
            .glassEffect(.clear.tint(share.hue.bodyColor.opacity(0.6)).interactive(), in: .capsule)
            .glassEffectID("action", in: glass)
    }
}

extension View {
    func droplet() -> some View {
        fontWeight(.semibold).padding(.horizontal, 16).frame(minHeight: 40).contentShape(.capsule)
    }
}

struct FolderPage: View {
    let share: Share
    let path: String

    var body: some View {
        ScrollView { FileList(share: share, path: path).padding(20) }
            .navigationTitle((path as NSString).lastPathComponent)
    }
}
