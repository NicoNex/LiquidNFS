#if os(iOS)
import FileProvider
import NFSKit
import UIKit
import WidgetKit

/// iOS apps can't mount disks: a share becomes a location in the Files app, served by our extension.
enum Mounter {
    struct Failure: LocalizedError { let errorDescription: String? }

    private static func domain(_ share: Share) -> NSFileProviderDomain {
        NSFileProviderDomain(identifier: .init(share.id.uuidString), displayName: share.name)
    }

    static func mount(_ share: Share, version: Int, servedPath: String) async throws -> String? {
        // Browsing inside the app needs no extension, so a refusal here isn't fatal; "Open in Files" reports it.
        try? await NSFileProviderManager.add(domain(share))
        try? await NSFileProviderManager(for: domain(share))?.signalEnumerator(for: .workingSet)
        return "NFSv\(version)"
    }

    static func unmount(_ share: Share) async throws {
        guard let known = try? await NSFileProviderManager.domains(), known.contains(where: { $0.identifier.rawValue == share.id.uuidString }),
              let manager = NSFileProviderManager(for: domain(share)) else { return }
        // Removing the location also deletes edits that haven't reached the server yet.
        let pending = PendingCounter()
        let enumerator = manager.enumeratorForPendingItems()
        guard try await pending.isEmpty(enumerator) else {
            throw Failure(errorDescription: String(localized: "“\(share.name)” still has changes to upload. Try again in a moment."))
        }
        try await NSFileProviderManager.remove(domain(share))
    }

    @MainActor static func open(_ share: Share, path: String = "/") async throws {
        guard let manager = NSFileProviderManager(for: domain(share)) else { throw NSFileProviderError(.providerNotFound) }
        let url = try await manager.getUserVisibleURL(for: .rootContainer)
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.scheme = "shareddocuments"
        if let target = parts?.url { await UIApplication.shared.open(target) }
    }

    static func sharesChanged() { WidgetCenter.shared.reloadAllTimelines() }

    private final class PendingCounter: NSObject, NSFileProviderEnumerationObserver, @unchecked Sendable {
        private var found = false
        private var done: CheckedContinuation<Bool, Error>?

        func isEmpty(_ enumerator: NSFileProviderPendingSetEnumerator) async throws -> Bool {
            try await withCheckedThrowingContinuation {
                done = $0
                enumerator.enumerateItems(for: self, startingAt: NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data))
            }
        }

        func didEnumerate(_ items: [any NSFileProviderItemProtocol]) { if !items.isEmpty { found = true } }
        func finishEnumerating(upTo nextPage: NSFileProviderPage?) { done?.resume(returning: !found); done = nil }
        func finishEnumeratingWithError(_ error: any Error) { done?.resume(throwing: error); done = nil }
    }
}
#endif
