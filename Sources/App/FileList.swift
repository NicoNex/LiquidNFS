import NFSKit
import SwiftUI
import UniformTypeIdentifiers

struct FileList: View {
    @Environment(AppModel.self) private var model
    let share: Share
    let path: String

    @ViewState private var entries: [NFSEntry]?
    @ViewState private var failure: String?
    @ViewState private var attempt = 0
    @AppStorage("filesAsGrid") private var asGrid = false
    #if os(iOS)
    @ViewState private var opener = FileOpener()
    #endif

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
                        Divider().padding(.leading, 58)
                    }
                }
            } else {
                ProgressView().padding(40)
            }
        }
        .task(id: attempt) { await load() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(asGrid ? "List" : "Grid", systemImage: asGrid ? "list.bullet" : "square.grid.2x2") {
                    withAnimation(.smooth) { asGrid.toggle() }
                }
            }
        }
        #if os(iOS)
        .modifier(FileOpenerPresenter(opener: opener))
        #endif
    }

    private func load() async {
        failure = nil
        do {
            let found = try await Demo.isOn ? Demo.list(share, path) : NFSPool.shared.run(share) { [path] in try await $0.list(path) }
            let sorted = found.filter { !$0.name.hasPrefix(".") }.sorted {
                $0.isDirectory != $1.isDirectory ? $0.isDirectory : $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            withAnimation(.smooth) { entries = sorted }
        } catch is CancellationError {
        } catch { failure = error.localizedDescription }
    }

    @ViewBuilder private func row(_ entry: NFSEntry) -> some View {
        let full = (path as NSString).appendingPathComponent(entry.name)
        let label = FileRow(share: share, path: full, entry: entry, asTile: asGrid)
        if entry.isDirectory {
            NavigationLink(value: full) { label }.buttonStyle(.plain)
        } else {
            Button {
                #if os(macOS)
                model.open(share, path: full)
                #else
                opener.open(share, full, entry)
                #endif
            } label: { label }.buttonStyle(.plain)
        }
    }
}

private struct FileRow: View {
    let share: Share
    let path: String
    let entry: NFSEntry
    let asTile: Bool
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
                    Text(entry.name).font(.callout).lineLimit(2, reservesSpace: true).truncationMode(.middle).multilineTextAlignment(.center)
                    Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            } else {
                HStack(spacing: 14) {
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

    private var corner: CGFloat { asTile ? 16 : 10 }

    private var detail: String {
        let date = entry.modified.formatted(date: .abbreviated, time: .omitted)
        return entry.isDirectory ? date : "\(entry.size.formatted(.byteCount(style: .file))) · \(date)"
    }
}
