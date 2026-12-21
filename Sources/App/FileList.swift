import NFSKit
import SwiftUI
import UniformTypeIdentifiers

struct FileList: View {
    @Environment(AppModel.self) private var model
    let share: Share
    let path: String

    /// The file picker is one for both, as SwiftUI shows only the last of several on a view.
    private enum Picking: Equatable { case destination([String]), uploads }

    @ViewState private var entries: [NFSEntry]?
    @ViewState private var failure: String?
    @ViewState private var attempt = 0
    @AppStorage("filesAsGrid") private var asGrid = false
    @ViewState private var opener = FileOpener()
    @ViewState private var selecting = false
    @ViewState private var selected: Set<String> = []
    @ViewState private var picking: Picking?
    @ViewState private var deleting: [String] = []
    @ViewState private var renaming: String?
    @ViewState private var creatingFolder = false
    @ViewState private var newName = ""

    var body: some View {
        LazyVStack(spacing: 0) {
            if let failure {
                ContentUnavailableView {
                    Label("Can't open this folder", systemImage: "exclamationmark.triangle")
                } description: { Text(failure) } actions: { Button("Try Again") { attempt += 1 }.buttonStyle(.glass) }
            } else if let entries {
                if entries.isEmpty { ContentUnavailableView("Empty folder", systemImage: "folder") }
                if asGrid {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 16)], spacing: 20) { ForEach(entries, content: row) }
                } else {
                    ForEach(entries) { entry in
                        row(entry)
                        Divider().padding(.leading, selecting ? 94 : 58)
                    }
                }
            } else {
                ProgressView().padding(40)
            }
        }
        .task(id: attempt) { await load() }
        .toolbar { toolbar }
        .dropDestination(for: URL.self) { urls, _ in
            guard !share.readOnly else { return false }
            upload(urls)
            return true
        }
        .fileImporter(isPresented: Binding { picking != nil } set: { if !$0 { picking = nil } },
                      allowedContentTypes: picking == .uploads ? [.item] : [.folder], allowsMultipleSelection: picking == .uploads) { [picking] result in
            guard case .success(let urls) = result, let picked = picking else { return }
            switch picked {
            case .destination(let paths): if let folder = urls.first { Transfers.shared.copy(share, paths, to: folder) }
            case .uploads: upload(urls)
            }
        }
        .confirmationDialog(deleting.count == 1 ? "Delete “\(deleting[0])”?" : "Delete \(deleting.count) items?",
                            isPresented: Binding { !deleting.isEmpty } set: { if !$0 { deleting = [] } }) {
            Button("Delete", role: .destructive) { [deleting] in
                let paths = deleting.map(full)
                change { nfs in for path in paths { try await nfs.delete(path, recursive: true) } }
            }
        } message: { Text("They are deleted from the server for good.") }
        .alert("Rename", isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } }) {
            TextField("Name", text: $newName)
            Button("Rename") { [renaming] in
                guard let old = renaming, let name = validName, name != old else { return }
                let (from, to) = (full(old), full(name))
                change { try await $0.move(from, to: to) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("New Folder", isPresented: $creatingFolder) {
            TextField("Name", text: $newName)
            Button("Create") {
                guard let name = validName else { return }
                let folder = full(name)
                change { try await $0.makeDirectory(folder) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .modifier(FileOpenerPresenter(opener: opener))
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if selecting {
            #if os(iOS)
            let placement = ToolbarItemPlacement.bottomBar
            #else
            let placement = ToolbarItemPlacement.primaryAction
            #endif
            ToolbarItemGroup(placement: placement) {
                // load() keeps the selection within the entries, so equal counts mean all of them.
                let all = selected.count == entries?.count
                Button(all ? "Deselect All" : "Select All") { selected = all ? [] : Set(entries?.map(\.name) ?? []) }
                Button("Copy to…", systemImage: "square.and.arrow.down") { picking = .destination(selected.map(full)) }
                    .disabled(selected.isEmpty)
                if !share.readOnly {
                    Button("Delete", systemImage: "trash", role: .destructive) { deleting = selected.sorted() }.disabled(selected.isEmpty)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Done", systemImage: "checkmark") { withAnimation(.smooth) { selecting = false } }.buttonStyle(.glassProminent)
            }
        } else {
            ToolbarItem(placement: .primaryAction) {
                Button("Select", systemImage: "checkmark.circle") { selected = []; withAnimation(.smooth) { selecting = true } }
                    .disabled(entries?.isEmpty ?? true)
            }
            if !share.readOnly {
                ToolbarItem(placement: .primaryAction) {
                    Menu("Add", systemImage: "plus") {
                        Button("New Folder", systemImage: "folder.badge.plus") { newName = ""; creatingFolder = true }
                        Button("Upload Files", systemImage: "square.and.arrow.up") { picking = .uploads }
                    }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button(asGrid ? "List" : "Grid", systemImage: asGrid ? "list.bullet" : "square.grid.2x2") {
                    withAnimation(.smooth) { asGrid.toggle() }
                }
            }
        }
    }

    private func full(_ name: String) -> String { (path as NSString).appendingPathComponent(name) }

    /// A name the server can take as one item in this folder, or nil.
    private var validName: String? {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name == "." || name == ".." || name.contains("/") ? nil : name
    }

    private func upload(_ urls: [URL]) { Transfers.shared.upload(share, urls, into: path) { attempt += 1 } }

    private func change(_ work: @escaping @Sendable (NFSClient) async throws -> Void) {
        opener.change(share, then: { done in
            if done { selecting = false }
            attempt += 1
        }, work)
    }

    private func load() async {
        failure = nil
        do {
            let found = try await Demo.isOn ? Demo.list(share, path) : NFSPool.shared.run(share) { [path] in try await $0.list(path) }
            try Task.checkCancellation() // a newer load is on its way
            let sorted = found.filter { !$0.name.hasPrefix(".") }.sorted {
                $0.isDirectory != $1.isDirectory ? $0.isDirectory : $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            withAnimation(.smooth) { entries = sorted }
            selected.formIntersection(sorted.map(\.name))
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }

    @ViewBuilder private func row(_ entry: NFSEntry) -> some View {
        let full = full(entry.name)
        let isSelected = selected.contains(entry.name)
        let label = FileRow(share: share, path: full, entry: entry, asTile: asGrid, selected: selecting ? isSelected : nil)
        Group {
            if selecting {
                Button { selected.formSymmetricDifference([entry.name]) } label: { label }
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
            } else if entry.isDirectory {
                NavigationLink(value: full) { label }
            } else {
                Button { opener.open(share, full, entry) } label: { label }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if !entry.isDirectory {
                Button("Quick Look", systemImage: "eye") { opener.open(share, full, entry) }
                #if os(macOS)
                Button("Open", systemImage: "arrow.up.forward.app") { model.open(share, path: full) }
                #endif
            }
            Button("Copy to…", systemImage: "square.and.arrow.down") { picking = .destination([full]) }
            if !share.readOnly {
                Button("Rename…", systemImage: "pencil") { newName = entry.name; renaming = entry.name }
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = [entry.name] }
            }
        }
    }
}

private struct FileRow: View {
    let share: Share
    let path: String
    let entry: NFSEntry
    let asTile: Bool
    /// Whether it's picked, while picking.
    let selected: Bool?
    @ViewState private var thumbnail: CGImage?

    private var symbol: String {
        if entry.isDirectory { return "folder.fill" }
        let type = entry.type ?? .data
        let known: [(UTType, String)] = [(.movie, "film"), (.audio, "waveform"), (.image, "photo"), (.pdf, "doc.richtext"), (.archive, "archivebox"), (.text, "doc.text")]
        return known.first { type.conforms(to: $0.0) }?.1 ?? "doc"
    }

    var body: some View {
        Group {
            if asTile {
                VStack(spacing: 6) {
                    Color.clear.aspectRatio(1, contentMode: .fit).overlay { icon }
                        .overlay(alignment: .topTrailing) { check.padding(6) }
                    Text(entry.name).font(.callout).lineLimit(2, reservesSpace: true).truncationMode(.middle).multilineTextAlignment(.center)
                    Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            } else {
                HStack(spacing: 14) {
                    check
                    icon.frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name).lineLimit(1).truncationMode(.middle)
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if entry.isDirectory { Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary) }
                }
                .padding(.vertical, 7)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .task(id: share.showsThumbnails ? entry : nil) {
            guard share.showsThumbnails else { return thumbnail = nil }
            thumbnail = Thumbnails.shared.cached(share, path, entry)
            guard thumbnail == nil, let image = await Thumbnails.shared.load(share, path, entry) else { return }
            withAnimation(.smooth) { thumbnail = image }
        }
    }

    @ViewBuilder private var icon: some View {
        if let thumbnail {
            // The overlay sizes the image to the slot, so scaledToFill can't spill past it.
            Color.clear.overlay { Image(decorative: thumbnail, scale: 1).resizable().scaledToFill() }
                .clipShape(.rect(cornerRadius: corner, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(.primary.opacity(0.1)) }
                .overlay {
                    if entry.type?.conforms(to: .movie) == true { Image(systemName: "play.fill").font(.caption).foregroundStyle(.white).shadow(radius: 3) }
                }
                .transition(.opacity)
        } else {
            Image(systemName: symbol).font(asTile ? .system(size: 40) : .title3)
                .foregroundStyle(entry.isDirectory ? AnyShapeStyle(share.hue.bodyColor) : AnyShapeStyle(.secondary))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(asTile ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: corner, style: .continuous))
        }
    }

    @ViewBuilder private var check: some View {
        if let selected { SelectionCheck(selected: selected, hue: share.hue, onGlass: asTile).font(.title2) }
    }

    private var corner: CGFloat { asTile ? 16 : 10 }

    private var detail: String {
        let date = entry.modified.formatted(date: .abbreviated, time: .omitted)
        return entry.isDirectory ? date : "\(entry.size.formatted(.byteCount(style: .file))) · \(date)"
    }
}

/// The tick of select mode, on file rows, tiles and share cards.
struct SelectionCheck: View {
    let selected: Bool
    let hue: Hue
    /// Over a picture or the liquid, where a bare circle would get lost.
    var onGlass = false

    var body: some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .symbolRenderingMode(.palette)
            .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary), selected ? AnyShapeStyle(hue.bodyColor) : AnyShapeStyle(.clear))
            .background(onGlass ? AnyShapeStyle(.thinMaterial) : AnyShapeStyle(.clear), in: .circle)
            .contentTransition(.symbolEffect(.replace))
            .transition(.scale.combined(with: .opacity))
    }
}
