import Foundation
import Security
import Testing
@testable import Ghostty

struct HolyArchiveProviderCredentialsTests {
    @Test func nativeKeychainStoresAndReplacesAnAppKeyWithoutAnEnvironmentExport() throws {
        // Synthetic secret in a unique test service, never the user's app or
        // agent-do entries. Exercise the native ACL and noninteractive read.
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
        try HolyArchiveProviderCredentials.save("synthetic-first", for: .openai, serviceName: service)
        #expect(try HolyArchiveProviderCredentials.read("OPENAI_API_KEY", serviceName: service) == "synthetic-first")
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
