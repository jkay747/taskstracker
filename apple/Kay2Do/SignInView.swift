import SwiftUI
import AuthenticationServices
import CryptoKit
import Security

/// Picks the screen for where you are: connecting, signing in, no list yet, or the list.
struct RootView: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        Group {
            switch store.phase {
            case .needsConfig: ConnectView()
            case .signedOut: SignInView()
            case .loading: ProgressView("Loading your list…").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .noList: NoListView()
            case .ready: ContentView()
            }
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(store.errorMessage ?? "")
        }
    }
}

private struct GateFrame<Content: View>: View {
    let lead: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Kay2-Do")
                    .font(.system(size: 40, weight: .semibold, design: .serif).italic())
                Text(lead)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                content
            }
            .padding(28)
            .frame(maxWidth: 480, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

struct ConnectView: View {
    @EnvironmentObject private var store: Store
    @State private var url = ""
    @State private var key = ""

    var body: some View {
        GateFrame(lead: "Connect the app to your Supabase project. Both values are under Project Settings → API in Supabase, and they're the same ones the web list uses.") {
            TextField("Project URL (https://….supabase.co)", text: $url)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
            TextField("anon public key", text: $key, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            Button("Connect") {
                store.connect(url: url, anonKey: key)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!url.hasPrefix("https://") || key.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }
}

struct SignInView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @Environment(\.colorScheme) private var colorScheme
    @State private var appleNonce = ""
    @State private var email = ""
    @State private var code = ""
    @State private var sentTo: String?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        GateFrame(lead: sentTo.map { "We emailed a sign-in link to \($0). Open it on this device (on iPhone, tap it in Mail) and Kay2-Do opens signed in." }
                  ?? "Sign in with Apple, Google, or your email. Use the same account as on the web list.") {
            if let notice = store.notice {
                Text(notice).font(.callout)
            }
            if sentTo == nil {
                SignInWithAppleButton(.continue) { request in
                    let nonce = Self.randomNonce()
                    appleNonce = nonce
                    request.requestedScopes = [.fullName, .email]
                    request.nonce = Self.sha256(nonce)
                } onCompletion: { result in
                    finishApple(result)
                }
                .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
                .disabled(busy)

                Button(action: google) {
                    HStack(spacing: 8) {
                        Text("G").font(.system(size: 17, weight: .bold, design: .rounded))
                        Text("Continue with Google").font(.system(size: 17, weight: .medium))
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.secondary.opacity(0.5)))
                .disabled(busy)

                HStack {
                    VStack { Divider() }
                    Text("or use your email").font(.footnote).foregroundStyle(.secondary)
                    VStack { Divider() }
                }
                .padding(.vertical, 4)

                TextField("Email", text: $email)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                    #endif
                    .onSubmit(send)
                Button("Send sign-in link", action: send)
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || !email.contains("@"))
            } else {
                Text("If the email has a 6-digit code instead, enter it here:")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                TextField("6-digit code", text: $code)
                    .textFieldStyle(.roundedBorder)
                    #if os(iOS)
                    .textContentType(.oneTimeCode)
                    .keyboardType(.numberPad)
                    #endif
                    .onSubmit(verify)
                HStack(spacing: 16) {
                    Button("Sign in", action: verify)
                        .buttonStyle(.borderedProminent)
                        .disabled(busy || code.filter(\.isNumber).count < 6)
                    Button("Send again", action: resend)
                        .buttonStyle(.borderless)
                        .disabled(busy)
                    Button("Use a different email") {
                        sentTo = nil; code = ""; error = nil
                    }
                    .buttonStyle(.borderless)
                }
            }
            if busy { ProgressView() }
            if let error {
                Text(error).foregroundStyle(.red).font(.callout)
            }
            HStack(spacing: 14) {
                Link("About Kay2-Do", destination: URL(string: "https://tasks.kay2ventures.com/about/")!)
                Link("Privacy Policy", destination: URL(string: "https://tasks.kay2ventures.com/privacy/")!)
            }
            .font(.footnote)
            .padding(.top, 8)
            if store.canChangeServer {
                Button("Connect to a different Supabase project") {
                    Task { await store.disconnect() }
                }
                .buttonStyle(.borderless)
                .font(.footnote)
                .padding(.top, 20)
            }
        }
    }

    private func send() {
        let address = email.trimmingCharacters(in: .whitespaces).lowercased()
        guard address.contains("@"), !busy else { return }
        busy = true; error = nil
        store.clearNotice()
        Task {
            defer { busy = false }
            do {
                try await store.sendCode(to: address)
                sentTo = address
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func finishApple(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let token = String(data: tokenData, encoding: .utf8) else {
                error = "Apple didn't send back a sign-in. Try again."
                return
            }
            let name = credential.fullName.map { PersonNameComponentsFormatter.localizedString(from: $0, style: .default) }
            let nonce = appleNonce
            busy = true; error = nil
            store.clearNotice()
            Task {
                defer { busy = false }
                do {
                    try await store.signInWithApple(idToken: token, nonce: nonce, fullName: name)
                } catch {
                    self.error = error.localizedDescription
                }
            }
        case .failure(let failure):
            if (failure as? ASAuthorizationError)?.code == .canceled { return }
            error = failure.localizedDescription
        }
    }

    private func google() {
        guard let url = store.googleSignInURL(), !busy else { return }
        busy = true; error = nil
        store.clearNotice()
        Task {
            defer { busy = false }
            do {
                let callback = try await webAuthenticationSession.authenticate(using: url, callbackURLScheme: "kay2do")
                store.open(callback)
            } catch {
                if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { return }
                self.error = error.localizedDescription
            }
        }
    }

    /// A random string for Sign in with Apple; Apple gets its SHA-256, Supabase the original.
    private static func randomNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<32).map { _ in UInt8.random(in: 0...255) }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func resend() {
        guard let address = sentTo else { return }
        email = address
        sentTo = nil
        send()
    }

    private func verify() {
        guard let address = sentTo, !busy else { return }
        busy = true; error = nil
        Task {
            defer { busy = false }
            do {
                try await store.verify(email: address, code: code)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct NoListView: View {
    @EnvironmentObject private var store: Store
    @State private var name = "Kay2-Do"
    @State private var busy = false

    var body: some View {
        GateFrame(lead: "You're signed in as \(store.myEmail) but aren't on a list yet. Make your own, or ask whoever shares a list with you to invite this email address.") {
            TextField("List name", text: $name)
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 16) {
                Button("Create My List") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do { try await store.createList(named: name) } catch { store.handle(error, doing: "create the list") }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy)
                Button("Check for Invites") {
                    Task { await store.checkForInvites() }
                }
                .buttonStyle(.borderless)
            }
            Button("Sign Out") {
                Task { await store.signOut() }
            }
            .buttonStyle(.borderless)
            .padding(.top, 12)
        }
    }
}
