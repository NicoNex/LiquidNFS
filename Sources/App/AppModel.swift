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
    @ObservationIgnored private let monitor = NWPathMonitor()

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
    }

    func status(_ share: Share) -> Status { statuses[share.id] ?? .off }
    var allOn: Bool { !shares.isEmpty && shares.allSatisfy(\.mounted) }

    // MARK: Mounting

    func setMounted(_ on: Bool, _ share: Share) {
        guard status(share) != .connecting else { return }
        update(share.id) { $0.mounted = on }
        Task { on ? await connect(share.id) : await disconnect(share.id) }
    }

    func setAll(_ on: Bool) { for share in shares where share.mounted != on { setMounted(on, share) } }

    private func connect(_ id: Share.ID) async {
        guard let share = shares.first(where: { $0.id == id }), status(share) != .connecting else { return }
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
            // Deleted or switched off while the server was answering.
            guard shares.first(where: { $0.id == id })?.mounted == true else { return try await Mounter.unmount(share) }
            if protocolName != nil || !wasOn { withAnimation(.smooth) { statuses[id] = .on(protocolName ?? "NFS") } }
            if let found, found.total > 0 { withAnimation(.smooth) { update(id) { $0.capacity = found } } }
        } catch {
            let hint = (error as? LocalizedError)?.recoverySuggestion
            withAnimation(.smooth) { statuses[id] = .failed(error.localizedDescription, hint: hint) }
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

    func reconnect() async {
        guard !Demo.isOn else { return }
        await NFSPool.shared.dropAll()
        await withTaskGroup { group in
            for share in shares where share.mounted { group.addTask { await self.connect(share.id) } }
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
            update(old.id) { ($0.showsThumbnails, $0.libnfs) = (edited.showsThumbnails, edited.libnfs) }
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
        let results = await withTaskGroup { group in
            for share in gone {
                group.addTask { () -> (Share.ID, String?) in
                    do { if !Demo.isOn { try await Mounter.unmount(share) } } catch { return (share.id, error.localizedDescription) }
                    await NFSPool.shared.drop(share.id)
                    return (share.id, nil)
                }
            }
            var results: [(Share.ID, String?)] = []
            for await result in group { results.append(result) }
            return results
        }
        let removed = Set(results.filter { $0.1 == nil }.map(\.0))
        withAnimation(.smooth) { shares.removeAll { removed.contains($0.id) } }
        for id in removed { statuses[id] = nil }
        persist()
        if let failure = results.lazy.compactMap(\.1).first { alert = failure }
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
        Task { do { try await Mounter.open(share, path: path) } catch { alert = error.localizedDescription } }
    }
}
