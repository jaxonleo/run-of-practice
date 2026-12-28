import SwiftUI

// Native sign-in: email, then the code from the email. Same look as the
// website's sign-in (dark hero with the logo, white sheet below).
struct SignInView: View {
    @ObservedObject var auth: AuthModel
    @State private var email = ""
    @State private var code = ""
    @State private var password = ""
    @State private var codeSent = false
    @State private var working = false
    @State private var resent = false
    @State private var resendIn = 0
    @State private var error: String?
    @FocusState private var focused: Bool

    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isReview: Bool { trimmedEmail.lowercased() == AppConfig.reviewEmail }
    private var trimmedCode: String { code.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            hero
            sheet
        }
        .background(Color(hex: 0x0A1D15).ignoresSafeArea())
        .onAppear { focused = true }
    }

    private var hero: some View {
        VStack(spacing: 10) {
            Image("LaunchLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)
            Text("Run of Practice")
                .font(.condensed(38, .black, relativeTo: .largeTitle))
                .foregroundStyle(.white)
            Text("ORGANIZE. EXECUTE. ELEVATE.")
                .font(.condensed(14, .semibold, relativeTo: .subheadline))
                .tracking(1.7)
                .foregroundStyle(Color(hex: 0x52B788))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, 24)
    }

    private var sheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !codeSent {
                Text("Welcome, Coach").font(.condensed(26, .black)).foregroundStyle(ROP.ink)
                Text("Enter your email. We'll send you a sign-in code.")
                    .font(.barlow(15)).foregroundStyle(ROP.textMuted)
                TextField("you@example.com", text: $email)
                    .textFieldStyle(ROPTextFieldStyle())
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.send)
                    .focused($focused)
                    .onSubmit { if !isReview { sendCode() } }
                    .accessibilityLabel("Email")
                if isReview {
                    SecureField("Password", text: $password)
                        .textFieldStyle(ROPTextFieldStyle())
                        .submitLabel(.go)
                        .onSubmit(signInForReview)
                }
                errorText
                if isReview {
                    Button(working ? "Signing in…" : "Sign In", action: signInForReview)
                        .buttonStyle(.ropPrimary)
                        .disabled(password.isEmpty || working)
                } else {
                    Button(working ? "Sending…" : "Send Code", action: sendCode)
                        .buttonStyle(.ropPrimary)
                        .disabled(trimmedEmail.isEmpty || working)
                }
                legal
            } else {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 34)).foregroundStyle(ROP.field)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(resent ? "Email sent again" : "Email sent").font(.condensed(26, .black)).foregroundStyle(ROP.ink)
                        Text(trimmedEmail).font(.barlow(15, .semibold)).foregroundStyle(ROP.inkSoft).lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
                .accessibilityElement(children: .combine)
                (Text("Tap ") + Text("Sign in to Run of Practice").bold() + Text(" in the email, or enter its code below. Not there? Check your spam folder."))
                    .font(.barlow(15)).foregroundStyle(ROP.textMuted).fixedSize(horizontal: false, vertical: true)
                mailButtons
                TextField("Code", text: $code)
                    .textFieldStyle(ROPTextFieldStyle())
                    .font(.mono(22, .medium))
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .focused($focused)
                    .accessibilityLabel("Sign-in code")
                    .onChange(of: code) { _, new in
                        // Paste or autofill of the full code signs in at once.
                        let digits = new.filter(\.isNumber)
                        if digits != new { code = digits }
                        // Codes are 8 digits (supabase/config.toml otp_length).
                        if digits.count == 8 { verify() }
                    }
                errorText
                if !trimmedCode.isEmpty {
                    Button(working ? "Verifying…" : "Verify & Sign In", action: verify)
                        .buttonStyle(.ropPrimary)
                        .disabled(working)
                }
                Button("Use a different email") {
                    codeSent = false; code = ""; error = nil; resent = false; resendIn = 0; focused = true
                }
                .buttonStyle(.ropGhost)
                Button(resendIn > 0 ? "Send again in \(resendIn)s" : "Send the email again") { sendCode() }
                    .font(.barlow(15, .semibold)).foregroundStyle(resendIn > 0 ? ROP.textDim : ROP.field)
                    .disabled(resendIn > 0 || working)
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 28)
        .padding(.bottom, Pad.isPad ? 36 : 20)
        .readableWidth(480)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24)
                .fill(ROP.surface)
                .ignoresSafeArea(edges: .bottom)
        )
    }

    /// One tap to the inbox: the coach's mail app, with any others below it.
    @ViewBuilder private var mailButtons: some View {
        let apps = MailApp.installed(for: trimmedEmail)
        if let first = apps.first {
            Button { UIApplication.shared.open(first.url) } label: { Label("Open \(first.name)", systemImage: "envelope.fill") }
                .buttonStyle(.ropPrimary)
            if apps.count > 1 {
                HStack(spacing: 18) {
                    ForEach(apps.dropFirst(), id: \.name) { app in
                        Button("Open \(app.name)") { UIApplication.shared.open(app.url) }
                            .font(.barlow(15, .semibold)).foregroundStyle(ROP.field)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 32)
            }
        }
    }

    private func countDown() {
        resendIn = 60
        Task {
            while resendIn > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                resendIn = max(0, resendIn - 1)
            }
        }
    }

    @ViewBuilder private var errorText: some View {
        if auth.signingInFromLink {
            HStack(spacing: 8) { ProgressView(); Text("Signing in…").font(.barlow(14)).foregroundStyle(ROP.textMuted) }
        } else if let message = error ?? auth.linkError {
            Text(message).font(.barlow(14)).foregroundStyle(ROP.danger)
        }
    }

    private var legal: some View {
        HStack(spacing: 4) {
            Text("By continuing you agree to our").foregroundStyle(ROP.textDim)
            Link("Terms", destination: AppConfig.websiteURL.appendingPathComponent("terms"))
            Text("and").foregroundStyle(ROP.textDim)
            Link("Privacy Policy", destination: AppConfig.websiteURL.appendingPathComponent("privacy"))
        }
        .font(.barlow(12))
        .tint(ROP.field)
        .frame(maxWidth: .infinity)
    }

    private func sendCode() {
        guard !trimmedEmail.isEmpty, !working else { return }
        working = true; error = nil
        Task {
            do {
                try await auth.sendCode(to: trimmedEmail)
                resent = codeSent
                codeSent = true
                // The keyboard stays down: the email is the next step.
                focused = false
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                countDown()
            } catch {
                self.error = error.localizedDescription
            }
            working = false
        }
    }

    private func signInForReview() {
        guard !password.isEmpty, !working else { return }
        working = true; error = nil
        Task {
            do { try await auth.signIn(email: trimmedEmail, password: password) }
            catch { self.error = "That didn't work. Check the password and try again." }
            working = false
        }
    }

    private func verify() {
        guard !trimmedCode.isEmpty, !working else { return }
        working = true; error = nil
        Task {
            do {
                try await auth.verify(email: trimmedEmail, code: trimmedCode)
            } catch {
                self.error = "That code didn't work. Check it and try again."
            }
            working = false
        }
    }
}

/// The mail apps on this phone. Their schemes are listed in Info.plist
/// (LSApplicationQueriesSchemes), which is what lets the app ask.
struct MailApp {
    let name: String
    let url: URL
    /// Addresses this app is the likely home of.
    var domains: [String] = []

    private static let all = [
        MailApp(name: "Mail", url: URL(string: "message://")!),
        MailApp(name: "Gmail", url: URL(string: "googlegmail://")!, domains: ["gmail.com", "googlemail.com"]),
        MailApp(name: "Outlook", url: URL(string: "ms-outlook://")!, domains: ["outlook.com", "hotmail.com", "live.com", "msn.com"]),
        MailApp(name: "Yahoo Mail", url: URL(string: "ymail://")!, domains: ["yahoo.com", "ymail.com", "aol.com"]),
    ]

    @MainActor static func installed(for email: String) -> [MailApp] {
        let domain = email.lowercased().split(separator: "@").last.map(String.init) ?? ""
        let here = all.filter { UIApplication.shared.canOpenURL($0.url) }
        return here.filter { $0.domains.contains(domain) } + here.filter { !$0.domains.contains(domain) }
    }
}

// First sign-in: the coach's name, as on the website's NameScreen.
struct NameView: View {
    @ObservedObject var store: AppStore
    @State private var first = ""
    @State private var last = ""
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Spacer()
            Text("What's your name?").font(.condensed(30, .black)).foregroundStyle(ROP.ink)
            Text("This is how other coaches on your teams see you.").font(.barlow(15)).foregroundStyle(ROP.textMuted)
            TextField("First name", text: $first).textFieldStyle(ROPTextFieldStyle()).textContentType(.givenName)
            TextField("Last name (optional)", text: $last).textFieldStyle(ROPTextFieldStyle()).textContentType(.familyName)
            if let error { Text(error).font(.barlow(14)).foregroundStyle(ROP.danger) }
            Button(saving ? "Saving…" : "Continue") {
                saving = true
                Task {
                    do { try await store.saveName(first: first.trimmingCharacters(in: .whitespaces), last: last.trimmingCharacters(in: .whitespaces)) }
                    catch { self.error = "Couldn't save. Try again." }
                    saving = false
                }
            }
            .buttonStyle(.ropPrimary)
            .disabled(first.trimmingCharacters(in: .whitespaces).isEmpty || saving)
            Spacer()
        }
        .padding(20)
        .background(ROP.canvas.ignoresSafeArea())
    }
}
