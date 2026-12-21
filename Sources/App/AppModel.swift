import Network
import NFSKit
import SwiftUI

@MainActor @Observable
final class AppModel {
    enum Status: Equatable {
        case off, connecting, on(String)
        case failed(String, hint: String?)

        var isOn: Bool { if case .on = self { true } else { false } }
    }

    static let shared = AppModel()

    private(set) var shares: [Share]
    private(set) var statuses: [Share.ID: Status] = [:]
    /// Something the user asked for went wrong outside a share's own card.
    var alert: String?
    #if os(macOS)
    /// Shares only a forced unmount can bring back, which the user has to allow.
    var stuck: [Share] = []
    #endif
    /// The last thing asked of each share: the next waits for it, or a mount and an unmount would run together.
    @ObservationIgnored private var turns: [Share.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var reconnecting: Task<Void, Never>?
    /// The one that hasn't begun yet.
    @ObservationIgnored private var queuedReconnect: Task<Void, Never>?

    private init() {
        shares = Demo.isOn ? Demo.shares : ShareStore.load()
        if Demo.isOn {
            for share in shares { statuses[share.id] = share.mounted ? .on(Demo.version(share)) : .off }
            return
        }
        // Reconnect when the network changes. The first update arrives at launch and mounts what was on.
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in await self?.reconnect() }
        }
        monitor.start(queue: .main)
        #if os(macOS)
        // Sleep can break a mount without the network ever changing.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3)) // Wi-Fi needs a moment
                await self?.reconnect()
            }
        }
        #endif
    }

    func status(_ share: Share) -> Status { statuses[share.id] ?? .off }
    var allOn: Bool { !shares.isEmpty && shares.allSatisfy(\.mounted) }

    // MARK: Mounting

    func setMounted(_ on: Bool, _ share: Share) {
        guard status(share) != .connecting else { return }
        update(share.id) { $0.mounted = on }
        inTurn(share.id) { on ? await self.connect(share.id) : await self.disconnect(share.id) }
    }

    @discardableResult
    private func inTurn(_ id: Share.ID, _ work: @escaping () async -> Void) -> Task<Void, Never> {
        let task = Task { [before = turns[id]] in
            await before?.value
            await work()
        }
        turns[id] = task
        return task
    }

    /// Turning all on also retries the ones that failed.
    func setAll(_ on: Bool) { for share in shares where share.mounted != on || on && !status(share).isOn { setMounted(on, share) } }

    private func connect(_ id: Share.ID) async {
        guard let share = shares.first(where: { $0.id == id }), share.mounted, status(share) != .connecting else { return }
        #if os(macOS)
        stuck.removeAll { $0.id == id } // what comes next says whether it still is
        #endif
        // Deleted, switched off or edited while the server was answering.
        func outdated() -> Bool {
            guard let now = shares.first(where: { $0.id == id }) else { return true }
            return !now.mounted || now.name != share.name || !now.mountsLike(share)
        }
        // One that is already on stays so while it's checked, or its file list would blink.
        let wasOn = status(share).isOn
        if !wasOn { withAnimation(.smooth) { statuses[id] = .connecting } }
        if Demo.isOn {
            try? await Task.sleep(for: .seconds(0.8))
            withAnimation(.smooth) { statuses[id] = .on(Demo.version(share)) }
            return
        }
        do {
            let (found, version, path) = try await NFSPool.shared.run(share) { nfs in
                (try? await nfs.capacity(), nfs.majorVersion, nfs.servedPath)
            }
            let protocolName = try await Mounter.mount(share, version: version, servedPath: path)
            if outdated() {
                do { try await Mounter.unmount(share) } catch { alert = error.localizedDescription }
                return
            }
            if protocolName != nil || !wasOn { withAnimation(.smooth) { statuses[id] = .on(protocolName ?? "NFS") } }
            if let found, found.total > 0 { withAnimation(.smooth) { update(id) { $0.capacity = found } } }
        } catch {
            if outdated() { return }
            let hint = (error as? LocalizedError)?.recoverySuggestion
            withAnimation(.smooth) { statuses[id] = .failed(error.localizedDescription, hint: hint) }
            #if os(macOS)
            if error is Mounter.Stuck { stuck.append(share) }
            #endif
        }
    }

    private func disconnect(_ id: Share.ID) async {
        guard let share = shares.first(where: { $0.id == id }) else { return }
        do {
            if !Demo.isOn { try await Mounter.unmount(share) }
            await NFSPool.shared.drop(id)
            withAnimation(.smooth) { statuses[id] = .off }
        } catch {
            // Still mounted, usually because a file on it is open: say so and keep the switch honest.
            update(id) { $0.mounted = true }
            alert = error.localizedDescription
        }
    }

    /// One at a time: waking and the network coming back ask for it together, and two would fight over a stuck mount.
    func reconnect() async {
        guard !Demo.isOn else { return }
        if let queuedReconnect { return await queuedReconnect.value }
        let task = Task { [reconnecting] in
            await reconnecting?.value
            queuedReconnect = nil
            await reconnectNow()
        }
        (reconnecting, queuedReconnect) = (task, task)
        await task.value
    }

    private func reconnectNow() async {
        await NFSPool.shared.dropAll()
        await withTaskGroup { group in
            for share in shares where share.mounted { group.addTask { await self.inTurn(share.id) { await self.connect(share.id) }.value } }
        }
    }

    // MARK: Editing

    func save(_ edited: Share) async {
        var edited = edited
        let taken = Set(shares.filter { $0.id != edited.id }.map { $0.name.lowercased() })
        let wanted = edited.name
        var n = 2
        while taken.contains(edited.name.lowercased()) { edited.name = "\(wanted) \(n)"; n += 1 }

        guard let old = shares.first(where: { $0.id == edited.id }) else {
            withAnimation(.bouncy) { shares.append(edited) }
            persist()
            return setMounted(true, edited)
        }
        // Nothing about the connection changed, so what's open on it can stay open.
        // NFSPool renews LiquidNFS's own connections once it sees the share changed.
        if edited.name == old.name, edited.mountsLike(old) {
            (edited.mounted, edited.capacity) = (old.mounted, old.capacity)
            update(old.id) { $0 = edited }
            if old.mounted, !status(old).isOn { await connect(old.id) }
            return
        }
        // The mount is named after the share and bound to its server: take the old one down first, whatever its status says.
        #if os(iOS)
        // But a location in Files finds its server by itself, and changes waiting to upload may need the new address.
        let stays = edited.name == old.name && edited.export == old.export
        #else
        let stays = false
        #endif
        do { if !stays, !Demo.isOn { try await Mounter.unmount(old) } } catch { return alert = error.localizedDescription }
        statuses[old.id] = .off
        await NFSPool.shared.drop(old.id)
        if !edited.mountsLike(old) { edited.capacity = nil }
        edited.mounted = old.mounted
        update(old.id) { $0 = edited }
        if edited.mounted { await connect(edited.id) }
    }

    /// Unmounts all of them at once and forgets those that came down; one that's busy stays, with an alert.
    /// True when every one is gone.
    @discardableResult
    func delete(_ gone: [Share]) async -> Bool {
        let (removed, failure) = await withTaskGroup { group in
            for share in gone {
                group.addTask { () -> (Share.ID, String?) in
                    do { if !Demo.isOn { try await Mounter.unmount(share) } } catch { return (share.id, error.localizedDescription) }
                    await NFSPool.shared.drop(share.id)
                    return (share.id, nil)
                }
            }
            var removed: Set<Share.ID> = [], failure: String?
            for await (id, error) in group { if let error { failure = error } else { removed.insert(id) } }
            return (removed, failure)
        }
        withAnimation(.smooth) { shares.removeAll { removed.contains($0.id) } }
        for id in removed { statuses[id] = nil }
        persist()
        if let failure { alert = failure }
        return removed.count == gone.count
    }

    private func update(_ id: Share.ID, _ change: (inout Share) -> Void) {
        guard let index = shares.firstIndex(where: { $0.id == id }) else { return }
        change(&shares[index])
        persist()
    }

    private func persist() {
        guard !Demo.isOn else { return }
        do { try ShareStore.save(shares) } catch { alert = error.localizedDescription }
        Mounter.sharesChanged()
    }
}

extension AppModel {
    func open(_ share: Share, path: String = "/") {
        Task {
            do { try await Mounter.open(share, path: path) } catch { report(error) }
        }
    }

    /// Says what went wrong with a file, and repairs the mount if that's why.
    func report(_ error: Error) {
        alert = error.localizedDescription
        #if os(macOS)
        if error is Mounter.NotAnswering { Task { await reconnect() } }
        #endif
    }

    #if os(macOS)
    func forceReconnect(_ shares: [Share]) {
        Task {
            for share in shares {
                // It may have come back by itself while the question was on screen.
                do { if try await Mounter.isFailing(share) { try await Mounter.unmount(share, force: true, timeout: 20) } } catch { alert = error.localizedDescription }
            }
            await reconnect()
        }
    }
    #endif
}
