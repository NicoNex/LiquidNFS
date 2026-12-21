import NFSKit
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Copies, uploads and the downloads behind previews, for the whole app: they go on while the user moves around,
/// each with its line in `TransferBar`.
@MainActor @Observable
final class Transfers {
    static let shared = Transfers()

    struct Job: Identifiable {
        let id = UUID()
        let name: String
        let upload: Bool
        let progress: Progress
        fileprivate(set) var task: Task<Void, Never>?

        func cancel() {
            progress.cancel()
            task?.cancel()
        }
    }

    private(set) var jobs: [Job] = []

    /// Copies files and folders from the share into a folder the user picked on this device.
    func copy(_ share: Share, _ paths: [String], to folder: URL) {
        start(share, paths.map { ($0 as NSString).lastPathComponent }) { client, progress in
            let allowed = folder.startAccessingSecurityScopedResource()
            defer { if allowed { folder.stopAccessingSecurityScopedResource() } }
            for path in paths {
                try await client.copy(path, into: folder, progress: Progress(totalUnitCount: 1, parent: progress, pendingUnitCount: 1))
            }
        }
    }

    /// Copies files and folders the user picked on this device into `folder` on the share.
    func upload(_ share: Share, _ urls: [URL], into folder: String, then done: @escaping () -> Void) {
        start(share, urls.map(\.lastPathComponent), upload: true, then: done) { client, progress in
            for url in urls {
                let allowed = url.startAccessingSecurityScopedResource()
                defer { if allowed { url.stopAccessingSecurityScopedResource() } }
                try await client.copy(url, into: folder, progress: Progress(totalUnitCount: 1, parent: progress, pendingUnitCount: 1))
            }
        }
    }

    /// Runs `work` as a job moving `names`. `done` runs after it, whether it worked or not.
    @discardableResult
    func start(_ share: Share, _ names: [String], upload: Bool = false, then done: @escaping () -> Void = {},
               _ work: @escaping (NFSClient, Progress) async throws -> Void) -> Job? {
        guard !Demo.isOn else { return nil }
        let progress = Progress(totalUnitCount: Int64(max(names.count, 1)))
        var job = Job(name: names.count == 1 ? names[0] : String(localized: "\(names.count) items"), upload: upload, progress: progress)
        let id = job.id
        job.task = Task {
            #if os(iOS)
            // A little more time when the user switches app, so a copy needn't start over.
            background[id] = UIApplication.shared.beginBackgroundTask { self.endBackground(id) }
            defer { endBackground(id) }
            #endif
            do { try await work(try await NFSPool.shared.client(for: share), progress) } catch {
                if !progress.isCancelled, !(error is CancellationError) { AppModel.shared.alert = error.localizedDescription }
            }
            withAnimation(.bouncy) { jobs.removeAll { $0.id == id } }
            done()
        }
        withAnimation(.bouncy) { jobs.append(job) }
        return job
    }

    #if os(iOS)
    @ObservationIgnored private var background: [Job.ID: UIBackgroundTaskIdentifier] = [:]

    /// Also when the time runs out: iOS kills an app that doesn't give it back.
    private func endBackground(_ id: Job.ID) {
        if let task = background.removeValue(forKey: id) { UIApplication.shared.endBackgroundTask(task) }
    }
    #endif
}

/// One line for each transfer, small and out of the way at the bottom: everything else stays in reach.
struct TransferBar: View {
    var body: some View {
        let jobs = Transfers.shared.jobs
        if !jobs.isEmpty {
            VStack(spacing: 12) { ForEach(jobs, content: row) }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .frame(maxWidth: 440)
                .glassEffect(.regular, in: .rect(cornerRadius: 22, style: .continuous))
                .padding(.horizontal, 16).padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func row(_ job: Transfers.Job) -> some View {
        HStack(spacing: 12) {
            Image(systemName: job.upload ? "arrow.up" : "arrow.down").font(.callout.bold()).foregroundStyle(.secondary)
                .accessibilityLabel(job.upload ? "Uploading" : "Downloading")
            // Progress isn't observable, so the line looks at it twice a second.
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                let done = job.progress.fractionCompleted
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(job.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(done, format: .percent.precision(.fractionLength(0))).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    ProgressView(value: done).tint(.accentColor)
                }
            }
            Button("Cancel", systemImage: "xmark") { job.cancel() }
                .labelStyle(.iconOnly).buttonStyle(.plain).font(.callout.bold()).foregroundStyle(.secondary)
                .frame(width: 30, height: 30).contentShape(.circle)
        }
        .accessibilityElement(children: .combine)
    }
}
