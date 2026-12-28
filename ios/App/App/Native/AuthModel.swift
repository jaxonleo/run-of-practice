import Foundation
import Supabase

// The app's own sign-in, independent of the website: email code (the same
// Supabase email OTP the website uses), with the session kept in the
// Keychain by supabase-swift and refreshed by it. Native screens ask for a
// current access token before each request.
@MainActor
final class AuthModel: ObservableObject {
    static let shared = AuthModel()

    enum State: Equatable {
        case loading
        case signedOut
        case signedIn(userId: String, email: String?)
    }

    @Published private(set) var state: State = .loading
    /// Shown on the sign-in screen when an email link couldn't sign in.
    @Published var linkError: String?
    @Published private(set) var signingInFromLink = false

    let client = SupabaseClient(
        supabaseURL: AppConfig.supabaseURL,
        supabaseKey: AppConfig.anonKey,
        options: SupabaseClientOptions(auth: .init(emitLocalSessionAsInitialSession: true))
    )

    /// Called with each new access token (live screen keeps its requests signed).
    var onTokenRefresh: ((String) -> Void)?

    private var listener: Task<Void, Never>?

    func start() {
        guard listener == nil else { return }
        #if DEBUG
        // Simulator QA only: `simctl launch` with SIMCTL_CHILD_ROP_QA_REFRESH_TOKEN
        // (minted by scripts/qa_login.mjs against staging) signs in as that
        // QA account. Compiled out of Release builds.
        if let token = ProcessInfo.processInfo.environment["ROP_QA_REFRESH_TOKEN"], !token.isEmpty {
            Task { _ = try? await client.auth.refreshSession(refreshToken: token) }
        }
        #endif
        listener = Task { [weak self] in
            guard let self else { return }
            for await (event, session) in self.client.auth.authStateChanges {
                self.apply(event: event, session: session)
            }
        }
    }

    private func apply(event: AuthChangeEvent, session: Session?) {
        switch event {
        case .signedOut, .userDeleted:
            state = .signedOut
        default:
            guard let session else {
                if event == .initialSession { state = .signedOut }
                return
            }
            // A stored session can be expired at launch; it's still ours (the
            // refresh happens on the first request, or later when the signal
            // comes back), so show the app from cache rather than sign-in.
            state = .signedIn(userId: session.user.id.uuidString.lowercased(), email: session.user.email)
            if event == .tokenRefreshed || event == .signedIn { onTokenRefresh?(session.accessToken) }
        }
    }

    func sendCode(to email: String) async throws {
        // redirectTo marks the request as the app's: its email gets the
        // one-tap sign-in button as well as the code.
        try await client.auth.signInWithOTP(email: email, redirectTo: AppConfig.signInLinkURL, shouldCreateUser: true)
    }

    func signIn(email: String, password: String) async throws {
        try await client.auth.signIn(email: email, password: password)
    }

    func verify(email: String, code: String) async throws {
        do {
            try await client.auth.verifyOTP(email: email, token: code, type: .email)
        } catch {
            // Same as the website: the first verify of a correct code
            // occasionally fails transiently; one quiet retry, and if the
            // first actually worked (lost response), we're signed in anyway.
            try? await Task.sleep(nanoseconds: 800_000_000)
            do {
                try await client.auth.verifyOTP(email: email, token: code, type: .email)
            } catch {
                if client.auth.currentSession != nil { return }
                throw error
            }
        }
    }

    /// The email's sign-in button (a Universal Link to /app/signin with a
    /// token_hash). Returns false for any other link.
    @discardableResult
    func handle(url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.path == AppConfig.signInLinkURL.path,
              let hash = parts.queryItems?.first(where: { $0.name == "token_hash" })?.value, !hash.isEmpty
        else { return false }
        linkError = nil
        signingInFromLink = true
        Task {
            do {
                try await client.auth.verifyOTP(tokenHash: hash, type: .email)
            } catch {
                // Already signed in from this same link (opened twice): fine.
                if client.auth.currentSession == nil {
                    linkError = "That sign-in link has expired or was already used. Enter the code from the email instead."
                }
            }
            signingInFromLink = false
        }
        return true
    }

    /// A current access token, refreshed if it has expired.
    func accessToken() async throws -> String {
        try await client.auth.session.accessToken
    }

    func signOut() async {
        WatchBridge.shared.clear()
        try? await client.auth.signOut()
        state = .signedOut
    }
}
