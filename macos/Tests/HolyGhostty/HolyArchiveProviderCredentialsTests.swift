import Foundation
import LocalAuthentication
import Security
import Testing
@testable import Ghostty

@Suite(.serialized)
struct HolyArchiveProviderCredentialsTests {
    @Test(arguments: [errSecSuccess, errSecItemNotFound, errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled])
    func existenceQueriesOnlyMetadataWithoutAuthenticationUI(status: OSStatus) {
        var calls = 0
        let exists = HolyArchiveProviderCredentials.hasStoredKey("OPENAI_API_KEY", serviceName: "test-metadata") { query, _ in
            calls += 1
            let query = query as NSDictionary
            #expect(query[kSecReturnData] == nil)
            #expect(query[kSecReturnAttributes] as? Bool == true)
            #expect((query[kSecUseAuthenticationContext] as? LAContext)?.interactionNotAllowed == true)
            #expect(query[kSecAttrService] as? String == "test-metadata")
            #expect(query[kSecAttrAccount] as? String == "OPENAI_API_KEY")
            return status
        }
        #expect(exists == (status == errSecSuccess || status == errSecInteractionNotAllowed))
        #expect(calls == 1)
    }

    @Test func intentionalReadMemoizesAndSeparatesServicesAndNames() throws {
        typealias Credentials = HolyArchiveProviderCredentials
        Credentials.resetSessionCacheForTesting()
        defer { Credentials.resetSessionCacheForTesting() }
        var calls = 0
        let reader: Credentials.KeychainReader = { query, result in
            calls += 1
            let query = query as NSDictionary
            #expect(query[kSecReturnData] as? Bool == true)
            #expect(query[kSecReturnAttributes] == nil)
            #expect(query[kSecUseAuthenticationContext] == nil)
            result?.pointee = Data("fixture-\(calls)".utf8) as CFData
            return errSecSuccess
        }
        for _ in 0..<3 {
            #expect(try Credentials.read("OPENAI_API_KEY", serviceName: "one", copyMatching: reader) == "fixture-1")
        }
        #expect(calls == 1)
        #expect(try Credentials.read("OPENAI_API_KEY", serviceName: "two", copyMatching: reader) == "fixture-2")
        #expect(try Credentials.read("ANTHROPIC_API_KEY", serviceName: "one", copyMatching: reader) == "fixture-3")
        Credentials.resetSessionCacheForTesting()
        #expect(try Credentials.read("OPENAI_API_KEY", serviceName: "one", copyMatching: reader) == "fixture-4")
    }

    @Test(arguments: [errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed])
    func deniedReadsLatchUntilReset(status: OSStatus) throws {
        typealias Credentials = HolyArchiveProviderCredentials
        Credentials.resetSessionCacheForTesting()
        defer { Credentials.resetSessionCacheForTesting() }
        var calls = 0
        let reader: Credentials.KeychainReader = { _, _ in calls += 1; return status }
        for _ in 0..<3 {
            #expect(throws: Credentials.CredentialError.self) {
                try Credentials.read("OPENAI_API_KEY", serviceName: "denied", copyMatching: reader)
            }
        }
        #expect(calls == 1)
        Credentials.resetSessionCacheForTesting()
        #expect(throws: Credentials.CredentialError.self) {
            try Credentials.read("OPENAI_API_KEY", serviceName: "denied", copyMatching: reader)
        }
        #expect(calls == 2)
    }

    @Test func concurrentIntentionalReadsReachTheReaderOnce() {
        typealias Credentials = HolyArchiveProviderCredentials
        Credentials.resetSessionCacheForTesting()
        defer { Credentials.resetSessionCacheForTesting() }
        let counter = CredentialReadCounter()
        DispatchQueue.concurrentPerform(iterations: 20) { _ in
            do {
                #expect(try Credentials.read("OPENAI_API_KEY", serviceName: "concurrent") { _, result in
                    counter.increment()
                    result?.pointee = Data("fixture".utf8) as CFData
                    return errSecSuccess
                } == "fixture")
            } catch {
                Issue.record(error)
            }
        }
        #expect(counter.count == 1)
    }

    @Test func nativeKeychainStoresAndReplacesAnAppKeyWithoutAnEnvironmentExport() throws {
        // Synthetic secret in a unique test service, never the user's app or
        // agent-do entries. Exercise native saves and session replacement.
        let service = "org.holyghostty.tests.provider-keys.\(UUID().uuidString)"
        defer {
            let status = SecItemDelete([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: "OPENAI_API_KEY",
            ] as CFDictionary)
            #expect(status == errSecSuccess || status == errSecItemNotFound)
        }
        #expect(try HolyArchiveProviderCredentials.read("OPENAI_API_KEY", serviceName: service) == nil)
        #expect(throws: HolyArchiveProviderCredentials.CredentialError.self) {
            try HolyArchiveProviderCredentials.read("OPENAI_API_KEY", serviceName: service) { _, _ in errSecUserCanceled }
        }
        try HolyArchiveProviderCredentials.save("synthetic-first", for: .openai, serviceName: service)
        #expect(HolyArchiveProviderCredentials.hasStoredKey("OPENAI_API_KEY", serviceName: service))
        #expect(try HolyArchiveProviderCredentials.read("OPENAI_API_KEY", serviceName: service) { _, _ in
            Issue.record("Successful save must replace the session denial")
            return errSecUserCanceled
        } == "synthetic-first")
        try HolyArchiveProviderCredentials.save("synthetic-replacement", for: .openai, serviceName: service)
        #expect(try HolyArchiveProviderCredentials.read("OPENAI_API_KEY", serviceName: service) == "synthetic-replacement")
        #expect(try HolyArchiveProviderCredentials.read("ANTHROPIC_API_KEY", serviceName: service) == nil)
    }

    @Test func theTestHostNeverOpensHolysKeychainEntryOrTheOperatorsKeys() async throws {
        typealias Credentials = HolyArchiveProviderCredentials
        // The rule, either way round, without a Keychain call.
        #expect(Credentials.mayOpen(serviceName: Credentials.service, hostedByTests: true) == false)
        #expect(Credentials.mayOpen(serviceName: Credentials.service, hostedByTests: false))
        #expect(Credentials.mayOpen(serviceName: "org.holyghostty.tests.provider-keys.x", hostedByTests: true))

        // This process is the test host. Stop here if it is not recognized as
        // one: nothing below may reach the operator's Keychain.
        try #require(Credentials.isHostedByTests)
        #expect(Credentials.mayOpen(serviceName: Credentials.service) == false)
        #expect(!Credentials.hasStoredKey("OPENAI_API_KEY", copyMatching: { _, _ in
            Issue.record("Test host inspected the operator's Keychain")
            return errSecSuccess
        }))
        #expect(!Credentials.hasConfiguredKey("OPENAI_API_KEY"))
        #expect(try Credentials.read("OPENAI_API_KEY") == nil)
        #expect(try Credentials.read("ANTHROPIC_API_KEY") == nil)
        #expect(throws: Credentials.CredentialError.self) {
            try Credentials.save("never-written", for: .openai)
        }
        await #expect(throws: Credentials.CredentialError.self) {
            try await Credentials.importStoredKey(for: .openai)
        }

        // The default lookup every model, catalog and embedder takes resolves
        // nothing here: no Keychain entry, and no login-shell export either.
        #expect(Credentials.lookup.peek("OPENAI_API_KEY") == nil)
        #expect(await Credentials.lookup.value("OPENAI_API_KEY") == nil)
        #expect(await Credentials.lookup.value("ANTHROPIC_API_KEY") == nil)
        #expect(await HolyArchiveOpenAIResearchModel().resolvedAPIKey() == nil)
        // The embedder the app builds, through the factory it builds it with.
        #expect(HolyArchiveEmbeddingProviderFactory.makeConfigured()?.isAvailable != true)
    }

    @Test func savedAppKeyWinsOverShellWithoutExportingIt() async {
        let lookup = HolyArchiveProviderCredentials.makeLookup(
            read: { $0 == "OPENAI_API_KEY" ? "app-fixture" : nil },
            shell: .fixed(["OPENAI_API_KEY": "shell-fixture", "ANTHROPIC_API_KEY": "legacy-fixture"])
        )
        #expect(lookup.peek("OPENAI_API_KEY") == "app-fixture")
        #expect(await lookup.value("OPENAI_API_KEY") == "app-fixture")
        #expect(await lookup.value("ANTHROPIC_API_KEY") == "legacy-fixture")
        #expect(await lookup.value("MISSING") == nil)
        let model = HolyArchiveOpenAIResearchModel(keyLookup: lookup)
        #expect(await model.resolvedAPIKey() == "app-fixture")
        let embeddings = HolyOpenAIEmbeddingProvider(apiKey: nil, keyLookup: lookup)
        #expect(embeddings.isAvailable)
    }

    @Test func deniedKeychainAccessNeverFallsThroughToAnotherAccount() async {
        let lookup = HolyArchiveProviderCredentials.makeLookup(
            read: { _ in throw HolyArchiveProviderCredentials.CredentialError.keychain(errSecInteractionNotAllowed) },
            shell: .init(peek: { _ in Issue.record("Denied app key used the shell fallback"); return "wrong-key" },
                         value: { _ in Issue.record("Denied app key used the shell fallback"); return "wrong-key" })
        )
        #expect(lookup.peek("OPENAI_API_KEY") == nil)
        #expect(await lookup.value("OPENAI_API_KEY") == nil)
        #expect(await HolyArchiveOpenAIResearchModel(keyLookup: lookup).resolvedAPIKey() == nil)
        #expect(!HolyOpenAIEmbeddingProvider(apiKey: nil, keyLookup: lookup).isAvailable)
    }
}

private final class CredentialReadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() {
        lock.lock()
        defer { lock.unlock() }
        value += 1
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
