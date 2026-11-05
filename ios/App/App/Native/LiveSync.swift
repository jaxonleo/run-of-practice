import Foundation
import Supabase

// Keeps the tabs current while the app is open: one Realtime channel with
// postgres_changes on the tables the screens show (published for this in
// 20261106000000). Row-level security applies per subscriber, so a coach
// only hears about rows they can read. Any change schedules one refresh,
// coalesced so a burst (a whole plan saved at once) costs a single reload.
// Stopped while the app is in the background; the refresh on return covers
// anything missed.
@MainActor
final class LiveSync {
    private let client: SupabaseClient
    private let onChange: @MainActor () -> Void
    private var channel: RealtimeChannelV2?
    private var subscriptions: [RealtimeSubscription] = []
    private var pending: Task<Void, Never>?

    static let tables = ["practices", "practice_activities", "practice_live_sessions", "players", "team_staff", "teams"]

    init(client: SupabaseClient = AuthModel.shared.client, onChange: @escaping @MainActor () -> Void) {
        self.client = client
        self.onChange = onChange
    }

    func start() {
        guard channel == nil else { return }
        let channel = client.channel("app-sync-\(UUID().uuidString.prefix(8))")
        subscriptions = Self.tables.map { table in
            channel.onPostgresChange(AnyAction.self, schema: "public", table: table) { [weak self] _ in
                Task { @MainActor in self?.changed() }
            }
        }
        self.channel = channel
        Task {
            // A failed join is retried by the Realtime client; the refreshes
            // on open, on return and on pull-to-refresh still cover us.
            try? await channel.subscribeWithError()
        }
    }

    func stop() {
        pending?.cancel()
        pending = nil
        subscriptions = []
        if let channel {
            self.channel = nil
            Task { await client.removeChannel(channel) }
        }
    }

    private func changed() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            self?.onChange()
        }
    }
}
