import Foundation
import Observation
import MyteamCore

/// One receipt per reply, shared by every view of the same event. Store only
/// opaque IDs on this Mac. Never import the sender's read state with a team.
@MainActor @Observable
package final class MessageInbox {
    package enum Destination: Hashable {
        case member(String), branch(UUID), secretary, group
    }

    package struct Receipt: Identifiable, Equatable {
        package let id: UUID
        package let destination: Destination

        package init(_ id: UUID, _ destination: Destination) {
            self.id = id
            self.destination = destination
        }

        package init?(_ event: GroupEvent) {
            switch event.kind {
            case .report(let role, _, _) where role == .secretary: self.init(event.id, .group)
            case .report(let role, _, _):
                self.init(event.id, event.branchID.map(Destination.branch) ?? .member(role.id))
            case .clarify where event.hits != nil: self.init(event.id, .group)
            default: return nil
            }
        }
    }

    private let defaults: UserDefaults?
    private static let key = "chat.unreadMessageIDs"
    private static let muteKey = "chat.muted"
    package private(set) var pending: [Receipt] = []
    package var sound: Bool {
        didSet { defaults?.set(!sound, forKey: Self.muteKey) }
    }
    @ObservationIgnored package var notify: ((Int, Bool) -> Void)?
    @ObservationIgnored private var batch: Set<UUID> = []
    @ObservationIgnored private var reminder: Task<Void, Never>?

    package init(defaults: UserDefaults?) {
        self.defaults = defaults
        sound = !(defaults?.bool(forKey: Self.muteKey) ?? false)
    }

    package func restore(from state: Archive) {
        guard let stored = defaults?.stringArray(forKey: Self.key) else { return }
        let ids = stored.compactMap(UUID.init(uuidString:))
        guard !ids.isEmpty else { return }
        let wanted = Set(ids)
        var found: [UUID: Receipt] = [:]
        for event in state.projects.events where wanted.contains(event.id) {
            found[event.id] = Receipt(event)
        }
        for turn in state.business?.secretaryTurns ?? [] where wanted.contains(turn.id) {
            found[turn.id] = Receipt(turn.id, .secretary)
        }
        pending = ids.compactMap { found[$0] }
        update()
    }

    package func receive(_ item: Receipt) {
        guard !contains(item.id) else { return }
        pending.append(item)
        update()
        guard notify != nil, sound else { return }
        batch.insert(item.id)
        guard reminder == nil else { return }
        // Let visible messages acknowledge themselves. A burst of parallel
        // completions makes at most one sound, even if some are already read.
        reminder = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard let self else { return }
            self.reminder = nil
            let play = self.sound && self.pending.contains { self.batch.contains($0.id) }
            self.batch.removeAll()
            if play { self.notify?(self.pending.count, true) }
        }
    }

    package func contains(_ id: UUID) -> Bool { pending.contains { $0.id == id } }

    package func read(_ id: UUID) {
        guard let i = pending.firstIndex(where: { $0.id == id }) else { return }
        pending.remove(at: i)
        update()
    }

    package func readAll() {
        pending.removeAll()
        update()
    }

    private func update() {
        defaults?.set(pending.map { $0.id.uuidString }, forKey: Self.key)
        notify?(pending.count, false)
    }
}
