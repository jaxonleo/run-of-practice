import SwiftUI

// Native sign-in: email, then the code from the email. Same look as the
// website's sign-in (dark hero with the logo, white sheet below).
struct SignInView: View {
    @ObservedObject var auth: AuthModel
    @State private var email = ""
    @State private var code = ""
    @State private var codeSent = false
    @State private var working = false
    @State private var error: String?
    @FocusState private var focused: Bool

    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }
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
                    .onSubmit(sendCode)
                    .accessibilityLabel("Email")
                errorText
                Button(working ? "Sending…" : "Send Code", action: sendCode)
                    .buttonStyle(.ropPrimary)
                    .disabled(trimmedEmail.isEmpty || working)
                legal
            } else {
                Text("Enter your code").font(.condensed(26, .black)).foregroundStyle(ROP.ink)
                (Text("We emailed ") + Text(trimmedEmail).bold() + Text(". Tap ") + Text("Sign in to Run of Practice").bold()
                    + Text(" in that email on this iPhone, or enter the code from it here."))
                    .font(.barlow(15)).foregroundStyle(ROP.textMuted)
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
                Button(working ? "Verifying…" : "Verify & Sign In", action: verify)
                    .buttonStyle(.ropPrimary)
                    .disabled(trimmedCode.isEmpty || working)
                Button("Use a different email") {
                    codeSent = false; code = ""; error = nil; focused = true
                }
                .buttonStyle(.ropGhost)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 28)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24)
                .fill(ROP.surface)
                .ignoresSafeArea(edges: .bottom)
        )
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
                codeSent = true
                focused = true
            } catch {
                self.error = error.localizedDescription
            }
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
