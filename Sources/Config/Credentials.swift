import AuraFrames
import Foundation
import Security
import SkylightClient

/// Wraps a Skylight token and device fingerprint for Keychain storage.
public struct SkylightCredentials: Codable, Sendable {
    public var token: Token
    public var fingerprint: String

    public init(token: Token, fingerprint: String) {
        self.token = token
        self.fingerprint = fingerprint
    }
}

/// An Aura login: the session token and the device IDs it was issued to. Aura has no refresh flow and
/// the token carries no expiry, so it's used until the server signs it out (a `401`).
public struct AuraCredentials: Codable, Sendable {
    public var identity: DeviceIdentity
    public var session: AuraSession

    public init(identity: DeviceIdentity, session: AuraSession) {
        self.identity = identity
        self.session = session
    }
}

/// Keychain helpers for frame service logins, one generic password item per service under `photosync`.
public enum CredentialStore {
    private static let service = "photosync"

    /// Loads the Skylight login.
    public static func load() throws -> SkylightCredentials {
        try load(account: "skylight", serviceName: "Skylight", login: "photosync login")
    }

    /// Saves the Skylight login (adds or updates).
    public static func save(_ creds: SkylightCredentials) throws {
        try save(creds, account: "skylight")
    }

    /// Loads the Aura login.
    public static func loadAura() throws -> AuraCredentials {
        try load(account: "aura", serviceName: "Aura", login: "photosync login aura")
    }

    /// Saves the Aura login (adds or updates).
    public static func saveAura(_ creds: AuraCredentials) throws {
        try save(creds, account: "aura")
    }

    /// Deletes the Skylight login.
    public static func delete() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "skylight",
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CredentialError.deleteFailed(status)
        }
    }

    private static func load<T: Decodable>(account: String, serviceName: String, login: String) throws -> T {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            throw CredentialError.notFound(service: serviceName, login: login)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func save<T: Encodable>(_ creds: T, account: String) throws {
        let data = try JSONEncoder().encode(creds)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attrs: [String: Any] = [kSecValueData as String: data]

        let updateStatus = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw CredentialError.saveFailed(addStatus)
            }
        } else if updateStatus != errSecSuccess {
            throw CredentialError.saveFailed(updateStatus)
        }
    }
}

public enum CredentialError: Error, LocalizedError {
    case notFound(service: String, login: String)
    /// The service ended the session, so the user has to log in again.
    case signedOut(service: String, login: String)
    case saveFailed(OSStatus)
    case deleteFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .notFound(let service, let login):
            "no \(service) credentials found — run `\(login)` first"
        case .signedOut(let service, let login):
            "\(service) signed PhotoSync out — run `\(login)` to log in again"
        case .saveFailed(let status):
            "failed to save credentials to Keychain (OSStatus \(status))"
        case .deleteFailed(let status):
            "failed to delete credentials from Keychain (OSStatus \(status))"
        }
    }
}
