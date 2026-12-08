import AppIntents
import NFSKit
import SwiftUI
import WidgetKit

@main
struct LiquidNFSWidgets: WidgetBundle {
    var body: some Widget {
        SharesWidget()
        MountAllControl()
    }
}

struct MountAllControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "mount-all") {
            ControlWidgetButton(action: MountAllIntent()) { Label("LiquidNFS", systemImage: "externaldrive.connected.to.line.below.fill") }
        }
        .displayName("Mount all network folders")
    }
}

struct SharesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "shares", provider: Provider()) { SharesView(shares: $0.shares) }
            .configurationDisplayName("Network Folders")
            .description("Your NFS shares and how full they are.")
            .supportedFamilies([.systemSmall, .systemMedium])
            .contentMarginsDisabled()
    }
}

struct Snapshot: TimelineEntry {
    let date = Date()
    let shares: [Share]
}

/// The app reloads this whenever a share changes, so there is nothing to poll.
struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Snapshot { Snapshot(shares: []) }
    func getSnapshot(in context: Context, completion: @escaping (Snapshot) -> Void) { completion(Snapshot(shares: ShareStore.load())) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Snapshot>) -> Void) {
        completion(Timeline(entries: [Snapshot(shares: ShareStore.load())], policy: .never))
    }
}

struct SharesView: View {
    @Environment(\.widgetFamily) private var family
    let shares: [Share]

    var body: some View {
        HStack(spacing: 0) {
            if shares.isEmpty { Text("No network folders yet").font(.headline).multilineTextAlignment(.center).padding().frame(maxWidth: .infinity, maxHeight: .infinity) }
            ForEach(shares.sorted { $0.mounted && !$1.mounted }.prefix(family == .systemSmall ? 1 : 3)) { share in
                VStack(alignment: .leading, spacing: 2) {
                    Text(share.name).font(.headline).lineLimit(1)
                    Spacer()
                    Text(share.mounted ? share.capacity.map { "\($0.free.formatted(.byteCount(style: .file))) free" } ?? LocalizedStringKey(share.host) : "Not mounted")
                        .font(.caption.weight(.semibold))
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(alignment: .bottom) {
                    Wave(level: max(0.08, share.capacity?.fraction ?? 0.3))
                        .fill(LinearGradient(colors: [share.hue.brightColor, share.hue.bodyColor], startPoint: .top, endPoint: .bottom))
                        .widgetAccentable()
                }
                .background(share.hue.deepColor)
                .saturation(share.mounted ? 1 : 0.25)
            }
        }
        .foregroundStyle(.white)
        .containerBackground(Hue.all[0].deepColor, for: .widget)
    }
}

private struct Wave: Shape {
    let level: Double

    func path(in rect: CGRect) -> Path {
        let top = rect.maxY - rect.height * level
        return Path { path in
            path.move(to: CGPoint(x: rect.minX, y: top))
            path.addCurve(to: CGPoint(x: rect.maxX, y: top), control1: CGPoint(x: rect.width * 0.35, y: top - 12), control2: CGPoint(x: rect.width * 0.65, y: top + 12))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        }
    }
}
