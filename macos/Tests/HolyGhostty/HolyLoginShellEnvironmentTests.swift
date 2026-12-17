import Foundation
import Testing
@testable import Ghostty

struct HolyLoginShellEnvironmentTests {
    @Test func probeIsANonInteractiveLoginShellWithTheMarkerAsAnArgument() {
        let probe = HolyLoginShellEnvironment.probe(marker: "MARK-1")
        #expect(probe.executablePath == "/bin/zsh")
        #expect(probe.arguments.first == "-lc")
        #expect(probe.arguments.last == "MARK-1")
        #expect(probe.arguments.contains { $0.contains("env -0") })
        // The marker is never interpolated into the script itself.
        #expect(probe.arguments[1].contains("MARK-1") == false)
    }

    @Test func parseReadsNULSeparatedExportsBetweenTheMarkers() {
        let stdout = "rc noise\nMARK" + "A=1\0B=x=y\0MULTI=line one\nline two\0NOEQUALS\0" + "MARK\nmore noise"
        let exports = HolyLoginShellEnvironment.parse(stdout, marker: "MARK")
        #expect(exports == ["A": "1", "B": "x=y", "MULTI": "line one\nline two"])
    }

    @Test func parseReturnsNilWithoutBothMarkers() {
        #expect(HolyLoginShellEnvironment.parse("A=1\0", marker: "MARK") == nil)
        #expect(HolyLoginShellEnvironment.parse("MARKA=1\0", marker: "MARK") == nil)
        #expect(HolyLoginShellEnvironment.parse("MARK", marker: "MARK") == nil)
        #expect(HolyLoginShellEnvironment.parse("MARKMARK", marker: "MARK") == [:])
    }

    @Test func overlayNeverOverridesAndTreatsBlankAsAbsent() {
        let process = ["PATH": "/usr/bin", "OPENAI_API_KEY": "   ", "HOME": "/Users/x"]
        let exports = [
            "PATH": "/opt/homebrew/bin",
            "OPENAI_API_KEY": "sk-shell",
            "NEW_ONE": "value",
            "BLANK": "  ",
            "_": "/usr/bin/env",
            "SHLVL": "2",
            "PWD": "/Users/x",
        ]
        let merged = HolyLoginShellEnvironment.overlay(exports, onto: process)
        #expect(merged["PATH"] == "/usr/bin")
        #expect(merged["OPENAI_API_KEY"] == "sk-shell")
        #expect(merged["NEW_ONE"] == "value")
        #expect(merged["HOME"] == "/Users/x")
        #expect(merged["BLANK"] == nil)
        #expect(merged["_"] == nil)
        #expect(merged["SHLVL"] == nil)
        #expect(merged["PWD"] == nil)
    }

    @Test func captureRunsTheProbeAndKeepsOnlyUsableExports() async {
        let marker = "HOLY-TEST-\(UUID().uuidString)"
        let probe = HolyLoginShellEnvironment.Probe(
            executablePath: "/bin/sh",
            arguments: [
                "-c",
                #"printf 'chatter\n'; printf %s "$1"; printf 'HOLY_T_A=alpha\0HOLY_T_BLANK= \0_=/usr/bin/env\0'; printf %s "$1""#,
                "holy-test",
                marker,
            ]
        )
        let exports = await HolyLoginShellEnvironment.capture(
            probe: probe,
            marker: marker,
            timeout: HolyLoginShellEnvironment.probeTimeout
        )
        #expect(exports == ["HOLY_T_A": "alpha"])
    }

    @Test func captureIsEmptyWhenTheShellFailsOrPrintsNoMarkers() async {
        let failing = HolyLoginShellEnvironment.Probe(executablePath: "/bin/sh", arguments: ["-c", "exit 3"])
        #expect(await HolyLoginShellEnvironment.capture(probe: failing, marker: "M", timeout: HolyLoginShellEnvironment.probeTimeout) == [:])
        let silent = HolyLoginShellEnvironment.Probe(executablePath: "/bin/sh", arguments: ["-c", "printf 'A=1'"])
        #expect(await HolyLoginShellEnvironment.capture(probe: silent, marker: "M", timeout: HolyLoginShellEnvironment.probeTimeout) == [:])
    }

    @Test func processEnvironmentWinsAndBlankFallsThrough() async {
        let fixed = HolyLoginShellEnvironment.Lookup.fixed(["OPENAI_API_KEY": "sk-shell", "BLANK": " "])
        #expect(fixed.peek("OPENAI_API_KEY") == "sk-shell")
        #expect(await fixed.value("OPENAI_API_KEY") == "sk-shell")
        #expect(fixed.peek("BLANK") == nil)
        #expect(await fixed.value("MISSING") == nil)
        #expect(HolyLoginShellEnvironment.Lookup.none.peek("OPENAI_API_KEY") == nil)

        let process = ["OPENAI_API_KEY": "sk-process"]
        #expect(HolyLoginShellEnvironment.peek("OPENAI_API_KEY", processEnvironment: process) == "sk-process")
        #expect(await HolyLoginShellEnvironment.value("OPENAI_API_KEY", processEnvironment: process) == "sk-process")
    }

    @Test func researchModelResolvesTheKeyThroughTheLookup() async throws {
        let explicit = HolyArchiveOpenAIResearchModel(apiKey: "sk-explicit", keyLookup: .fixed(["OPENAI_API_KEY": "sk-shell"]))
        #expect(await explicit.resolvedAPIKey() == "sk-explicit")

        let fromShell = HolyArchiveOpenAIResearchModel(apiKey: nil, keyLookup: .fixed(["OPENAI_API_KEY": "sk-shell"]))
        #expect(await fromShell.resolvedAPIKey() == "sk-shell")

        let nowhere = HolyArchiveOpenAIResearchModel(apiKey: " ", keyLookup: .none)
        #expect(await nowhere.resolvedAPIKey() == nil)
        await #expect(throws: HolyArchiveResearchError.self) {
            _ = try await nowhere.respond(.init(
                model: "gpt-test", reasoningEffort: "low", instructions: "", input: [],
                previousResponseID: nil, tools: [], allowTools: false
            ))
        }
        let message = HolyArchiveResearchError.missingAPIKey.errorDescription ?? ""
        #expect(message.contains("OPENAI_API_KEY"))
        #expect(message.contains("API keys"))
        #expect(message.contains("Library → Ask"))
    }

    @Test func embeddingsRequireAnExplicitProviderEvenWhenKeysExist() throws {
        let name = "HolyEmbeddingDefaults-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let lookup = HolyLoginShellEnvironment.Lookup(
            peek: { _ in Issue.record("Disabled embeddings inspected a key"); return "fixture" },
            value: { _ in Issue.record("Disabled embeddings read a key"); return "fixture" }
        )
        #expect(HolyArchiveEmbeddingProviderFactory.makeConfigured(defaults: defaults, keyLookup: lookup) == nil)
        for selection in ["off", "none", "disabled", "", "unknown"] {
            defaults.set(selection, forKey: "holy.archive.embedding.provider")
            #expect(HolyArchiveEmbeddingProviderFactory.makeConfigured(defaults: defaults, keyLookup: lookup) == nil)
        }
    }

    @Test func embeddingProvidersBecomeAvailableThroughTheLookup() {
        let shell = HolyLoginShellEnvironment.Lookup.fixed([
            "OPENAI_API_KEY": "sk-o", "VOYAGE_API_KEY": "sk-v", "COHERE_API_KEY": "sk-c",
        ])
        #expect(HolyOpenAIEmbeddingProvider(apiKey: nil, keyLookup: HolyLoginShellEnvironment.Lookup.none).isAvailable == false)
        #expect(HolyOpenAIEmbeddingProvider(apiKey: nil, keyLookup: shell).isAvailable)
        #expect(HolyVoyageEmbeddingProvider(apiKey: nil, keyLookup: shell).isAvailable)
        #expect(HolyCohereEmbeddingProvider(apiKey: nil, keyLookup: shell).isAvailable)
        #expect(HolyCohereEmbeddingProvider(apiKey: "", keyLookup: HolyLoginShellEnvironment.Lookup.none).isAvailable == false)

        let defaults = UserDefaults(suiteName: "HolyLoginShellEnvironmentTests-\(UUID().uuidString)")!
        defaults.set("openai", forKey: "holy.archive.embedding.provider")
        let configured = HolyArchiveEmbeddingProviderFactory.makeConfigured(
            defaults: defaults, environment: [:], keyLookup: shell
        )
        #expect(configured?.isAvailable == true)
        let unconfigured = HolyArchiveEmbeddingProviderFactory.makeConfigured(
            defaults: defaults, environment: [:], keyLookup: HolyLoginShellEnvironment.Lookup.none
        )
        #expect(unconfigured?.isAvailable == false)
    }
}
