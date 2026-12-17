import Foundation
import LocalAuthentication
import Security

/// App credentials belong to Holy's Keychain service. They are never exported
/// to shells, defaults, chats, or the agent-do store. Import is an explicit UI
/// action and uses agent-do's protected, named credential-read path once.
enum HolyArchiveProviderCredentials {
    static let service = "org.holyghostty.app.provider-keys"

    typealias KeychainReader = (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus

    private struct SessionKey: Hashable {
        let service: String
        let name: String
    }

    // Hold the lock through each native read/save so concurrent requests cannot
    // prompt twice or restore an old value after a replacement has been saved.
    private final class SessionCache: @unchecked Sendable {
        let lock = NSLock()
        var entries: [SessionKey: Result<String, CredentialError>] = [:]
    }

    private static let session = SessionCache()

    static func resetSessionCacheForTesting() {
        session.lock.lock()
        defer { session.lock.unlock() }
        session.entries.removeAll()
    }

    /// The test host is another binary than the installed app and is signed
    /// afresh on every build, so macOS asks the operator before it lets that
    /// binary read Holy's Keychain entry. Under tests nothing here opens
    /// Holy's entry, runs the agent-do credential read, or falls back to the
    /// login shell's exports. A test passes the key it needs, or has none.
    static var isHostedByTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// The test host may open any Keychain service but Holy's own.
    static func mayOpen(serviceName: String, hostedByTests: Bool = isHostedByTests) -> Bool {
        !(hostedByTests && serviceName == service)
    }

    enum CredentialError: LocalizedError {
        case unavailable(String)
        case keychain(OSStatus)
        case importFailed
        case empty

        var errorDescription: String? {
            switch self {
            case let .unavailable(name): missingKeyMessage(name)
            case let .keychain(status): "Holy could not access its saved API key (Keychain status \(status)). Open API keys in Library → Ask to reconnect it."
            case .importFailed: "The stored key was not imported. Allow the Keychain request yourself, or paste a key into Holy."
            case .empty: "Enter an API key first."
            }
        }
    }

    static func missingKeyMessage(_ name: String) -> String {
        guard HolyArchiveResearchProvider.allCases.contains(where: { $0.keyName == name }) else {
            return HolyLoginShellEnvironment.missingVariableMessage(name)
        }
        return "\(name) is unavailable. Open API keys in Library → Ask to save or import a key for Holy."
    }

    private static func query(_ name: String, serviceName: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: serviceName,
         kSecAttrAccount as String: name]
    }

    /// Passive readiness inspects attributes only, with authentication UI disabled.
    static func hasStoredKey(
        _ name: String, serviceName: String = service,
        copyMatching: KeychainReader = SecItemCopyMatching
    ) -> Bool {
        guard mayOpen(serviceName: serviceName) else { return false }
        var query = query(name, serviceName: serviceName)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let context = LAContext()
        context.interactionNotAllowed = true
        query[kSecUseAuthenticationContext as String] = context
        let status = copyMatching(query as CFDictionary, nil)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    static func hasConfiguredKey(_ name: String) -> Bool {
        hasStoredKey(name) || (!isHostedByTests && HolyLoginShellEnvironment.Lookup.shared.peek(name) != nil)
    }

    /// Only intentional API operations read secret bytes. One-time permission
    /// and denial both last for this app session; neither reaches disk or env.
    static func read(
        _ name: String, serviceName: String = service,
        copyMatching: KeychainReader = SecItemCopyMatching
    ) throws -> String? {
        guard mayOpen(serviceName: serviceName) else { return nil }
        session.lock.lock()
        defer { session.lock.unlock() }
        let key = SessionKey(service: serviceName, name: name)
        if let cached = session.entries[key] { return try cached.get() }
        var query = query(name, serviceName: serviceName)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = copyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        if [errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed].contains(status) {
            session.entries[key] = .failure(.keychain(status))
        }
        guard status == errSecSuccess else { throw CredentialError.keychain(status) }
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8)?.holyArchiveNilIfBlank else {
            throw CredentialError.empty
        }
        session.entries[key] = .success(value)
        return value
    }

    static func save(_ value: String, for provider: HolyArchiveResearchProvider, serviceName: String = service) throws {
        guard let value = value.holyArchiveNilIfBlank else { throw CredentialError.empty }
        guard mayOpen(serviceName: serviceName) else {
            throw CredentialError.keychain(errSecInteractionNotAllowed)
        }
        session.lock.lock()
        defer { session.lock.unlock() }
        let query = query(provider.keyName, serviceName: serviceName)
        let attributes: [String: Any] = [kSecValueData as String: Data(value.utf8)]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query.merging(attributes) { _, new in new }
            item[kSecAttrLabel as String] = "Holy Ghostty \(provider.title) API key"
            // The creating app is trusted by the default Keychain ACL. Do not
            // add /usr/bin/security or grant access to all applications.
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw CredentialError.keychain(added) }
        } else if status != errSecSuccess {
            throw CredentialError.keychain(status)
        }
        session.entries[SessionKey(service: serviceName, name: provider.keyName)] = .success(value)
    }

    static func importStoredKey(for provider: HolyArchiveResearchProvider) async throws {
        guard !isHostedByTests else { throw CredentialError.importFailed }
        guard let binary = await HolyBoardExecutableResolver.agentDo.binaryPath() else { throw CredentialError.importFailed }
        let result = await HolyRestoreProcessRunner.run(
            executablePath: binary, arguments: ["creds", "get", provider.keyName, "--reveal"],
            timeout: 120, stdinData: Data()
        )
        // Never surface stdout/stderr from a credential subprocess, including
        // on failure. The secret travels only through the pipe into Keychain.
        guard case let .success(output) = result, output.exitCode == 0,
              let key = output.stdout.holyArchiveNilIfBlank else { throw CredentialError.importFailed }
        try save(key, for: provider)
    }

    static let lookup: HolyLoginShellEnvironment.Lookup = isHostedByTests
        ? .none
        : makeLookup(read: { try read($0) }, shell: .shared)

    /// App configuration wins over legacy environment exports. A denied app
    /// key fails closed instead of quietly selecting another account's key.
    static func makeLookup(
        read: @escaping @Sendable (String) throws -> String?,
        shell: HolyLoginShellEnvironment.Lookup
    ) -> HolyLoginShellEnvironment.Lookup {
        .init(peek: { name in
            do {
                if let key = try read(name) { return key }
                return shell.peek(name)
            } catch { return nil }
        }, value: { name in
            do {
                if let key = try read(name) { return key }
                return await shell.value(name)
            } catch { return nil }
        })
    }
}
