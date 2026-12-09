import ArgumentParser
import AuraFrames
import Foundation
import SkylightClient
import Config

extension SyncTarget.Kind: ExpressibleByArgument {}

struct LoginCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "login",
        abstract: "Log in to a frame service: skylight (the default) or aura."
    )

    @Argument(help: "The service to log in to: skylight or aura.")
    var service: SyncTarget.Kind = .skylight

    mutating func run() async throws {
        switch service {
        case .skylight:
            try await loginSkylight()
        case .aura:
            try await loginAura()
        }
    }

    private func loginSkylight() async throws {
        let pkce = try SkylightAuth.PKCE.generate()
        let fingerprint = try SkylightAuth.newFingerprint()
        let url = SkylightAuth.authorizeURL(challenge: pkce.challenge)

        print("Open this URL in your browser to log in:\n")
        print("  \(url.absoluteString)\n")
        print("After logging in, paste the full redirect URL or the code here:")

        guard let raw = readLine(strippingNewline: true), !raw.isEmpty else {
            throw LoginError.noInput
        }

        let code = try SkylightAuth.extractCode(from: raw)
        print("Exchanging code...")
        let token = try await SkylightAuth.exchangeCode(code, verifier: pkce.verifier, fingerprint: fingerprint)

        let creds = SkylightCredentials(token: token, fingerprint: fingerprint)
        try CredentialStore.save(creds)
        print("Logged in. Credentials saved to Keychain.")
    }

    /// Aura has only email and password login. The password is used once and not stored: the session token
    /// it returns has no expiry or refresh flow, so it's kept until Aura signs it out.
    private func loginAura() async throws {
        print("Aura email: ", terminator: "")
        guard let email = readLine(strippingNewline: true)?.trimmingCharacters(in: .whitespaces), !email.isEmpty else {
            throw LoginError.noInput
        }
        var buffer = [CChar](repeating: 0, count: 1024)
        guard let raw = readpassphrase("Aura password: ", &buffer, buffer.count, 0) else {
            throw LoginError.noInput
        }
        let password = String(cString: raw)
        buffer = [CChar](repeating: 0, count: buffer.count)
        guard !password.isEmpty else {
            throw LoginError.noInput
        }

        // Reusing the device IDs from an earlier login keeps Aura from seeing a new device each time.
        let identity = (try? CredentialStore.loadAura().identity) ?? .random()
        let client = AuraClient(identity: identity)
        let session: AuraSession
        do {
            session = try await client.login(email: email, password: password)
        } catch AuraError.wrongCredentials {
            throw LoginError.wrongPassword
        } catch let error as AuraError {
            throw LoginError.aura("\(error)")
        } catch {
            // The runtime's errors describe the whole request, so only the type is shown.
            throw LoginError.aura(String(describing: type(of: error)))
        }
        try CredentialStore.saveAura(AuraCredentials(identity: identity, session: session))
        print("Logged in to Aura. The session is saved to the Keychain; the password isn't.")
    }
}

enum LoginError: Error, LocalizedError {
    case noInput
    case wrongPassword
    case aura(String)

    var errorDescription: String? {
        switch self {
        case .noInput: "no input provided"
        case .wrongPassword: "Aura says the email or password is wrong"
        case .aura(let detail): "Aura login failed: \(detail)"
        }
    }
}
