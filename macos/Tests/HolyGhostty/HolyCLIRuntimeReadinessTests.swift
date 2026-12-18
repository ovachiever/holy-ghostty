import Foundation
import Testing
@testable import Ghostty

struct HolyCLIRuntimeReadinessTests {
    @Test func agentDoContractSupportIsExplicitAndLegacyOutputStaysCompatible() {
        #expect(HolySetupPrerequisites.parse("agent-do=1").agentDoV2)
        #expect(HolySetupPrerequisites.parse("agent-do=1\nagent-do-v2=1").agentDoV2)
        let legacy = HolySetupPrerequisites.parse("agent-do=1\nagent-do-v2=0")
        #expect(legacy.agentDo)
        #expect(!legacy.agentDoV2)
        #expect(!HolySetupPrerequisites.parse("agent-do-v2=0\nagent-do=1").agentDoV2)
        #expect(HolySetupPrerequisites.probeScript.contains("\"$agent_do_bin\" manna state --help"))
    }

    @Test func unsupportedBinaryNeverOffersSignInEvenWhenAuthenticationIsPresent() throws {
        var value = payload()
        var rows = try #require(value["runtimes"] as? [[String: Any]])
        rows[3]["binary"] = fact("unsupported", "version_unverified")
        rows[3]["authentication"] = fact("healthy", "auth_present")
        value["runtimes"] = rows
        let row = try HolyCLIReadinessSnapshot.decode(JSONSerialization.data(withJSONObject: value)).runtimes[3]
        #expect(HolyWelcomeHarnessStatus.of(row) == .unsupportedVersion(row.binary.explanation))
        #expect(HolyCLIReadinessFact(state: .unsupported, code: "version_unsupported").explanation
            == "Installed CLI version is older than Holy requires (OpenCode v2+ required). Upgrade this CLI, then Check Again.")
    }

    private func payload() -> [String: Any] {
        ["protocolVersion": 1, "directory": "/owned/fixture", "runtimes": ["claude", "codex", "antigravity", "opencode", "shoggoth"].map { runtime in
            ["runtime": runtime, "executable": "/owned/fixture/\(runtime)", "version": "1.0.0", "expectedVersion": "1.0.0",
             "helperGeneration": 11, "binary": fact(), "authentication": fact(), "helper": fact(),
             "integration": fact(), "hooks": fact(), "capabilities": fact(), "unavailableEvents": []] as [String: Any]
        }]
    }

    private func fact(_ state: String = "healthy", _ code: String = "hooks_approved") -> [String: String] {
        ["state": state, "code": code]
    }

    @Test func completeSnapshotKeepsEveryRuntimeAndDoesNotRequireUsage() throws {
        let snapshot = try HolyCLIReadinessSnapshot.decode(JSONSerialization.data(withJSONObject: payload()))
        #expect(snapshot.runtimes.map(\.runtime) == ["claude", "codex", "antigravity", "opencode", "shoggoth"])
        #expect(snapshot.runtimes.allSatisfy { $0.state == .healthy })
    }

    @Test(arguments: ["missing", "unavailable", "unsupported", "stale"])
    func sharedUIStatusNeverPromotesALimitationToHealthy(state: String) throws {
        var value = payload()
        var rows = try #require(value["runtimes"] as? [[String: Any]])
        rows[1]["hooks"] = fact(state, "hooks_unapproved")
        value["runtimes"] = rows
        let snapshot = try HolyCLIReadinessSnapshot.decode(JSONSerialization.data(withJSONObject: value))
        #expect(snapshot.runtimes[1].state.rawValue == state)
        #expect(snapshot.runtimes[1].hooks.explanation.contains("/hooks"))
        #expect(snapshot.runtimes[0].state == .healthy)
    }

    @Test func partialUnknownOrDuplicateRuntimeSnapshotsFailClosed() throws {
        var value = payload()
        var rows = try #require(value["runtimes"] as? [[String: Any]])
        rows.removeLast()
        value["runtimes"] = rows
        #expect(throws: (any Error).self) { try HolyCLIReadinessSnapshot.decode(JSONSerialization.data(withJSONObject: value)) }
        rows.append(rows[0])
        value["runtimes"] = rows
        #expect(throws: (any Error).self) { try HolyCLIReadinessSnapshot.decode(JSONSerialization.data(withJSONObject: value)) }
    }

    @Test func unknownWireStatusFailsClosedAndUnknownReasonNeverLeaksRawText() throws {
        var value = payload()
        var rows = try #require(value["runtimes"] as? [[String: Any]])
        rows[0]["hooks"] = fact("maybe", "fixture-private-secret")
        value["runtimes"] = rows
        #expect(throws: (any Error).self) { try HolyCLIReadinessSnapshot.decode(JSONSerialization.data(withJSONObject: value)) }
        let reason = HolyCLIReadinessFact(state: .unavailable, code: "fixture-private-secret")
        #expect(!reason.explanation.contains("fixture-private-secret"))
    }

    @Test func rejectedAndUnconfirmedRestoreRemainVisibleWithoutConversationEvidence() {
        let rejected = HolyRestoreObservation(outcome: .rejected, reason: "Provider rejected the recorded conversation")
        let detail = HolyCLIRuntimeReadiness.sessionEvidence(metadata: nil, restore: rejected)
        #expect(detail.contains("rejected"))
        #expect(detail.contains("fallback shell does not confirm"))
        #expect(HolyCLIRuntimeReadiness.sessionEvidence(metadata: nil, restore: .unconfirmed("No confirmation"))
            .contains("unconfirmed"))
        #expect(HolyCLIRuntimeReadiness.sessionEvidence(metadata: nil, restore: nil).contains("not been observed"))
    }

    @Test func selectedRepairManifestContainsOnlyItsRuntimeAndCommonHelper() throws {
        let helper = URL(fileURLWithPath: "/owned/fixture/.local/share/holy-ghostty/agent-state-hook.sh")
        for runtime in ["claude", "codex", "antigravity", "opencode"] {
            let data = try HolyAgentStateBridge.remoteInstallationManifest(helperURL: helper, runtime: runtime)
            let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let docs = try #require(manifest["hookDocuments"] as? [[String: Any]])
            let files = try #require(manifest["exactFiles"] as? [[String: Any]])
            #expect(docs.compactMap { $0["source"] as? String }
                == (runtime == "opencode" ? [] : [runtime == "antigravity" ? "gemini" : runtime]))
            #expect(files.contains { $0["id"] as? String == "opencode" } == (runtime == "opencode"))
            #expect(files.count == (runtime == "claude" ? 0 : 1))
            #expect(manifest["selectedRuntime"] as? String == runtime)
        }
        #expect(throws: (any Error).self) {
            try HolyAgentStateBridge.remoteInstallationManifest(helperURL: helper, runtime: "unsupported")
        }
    }

    @Test func openCodeCapabilityAndTitleAreFirstClassAndEveryLimitationIsExplained() throws {
        let capability = try #require(HolyAgentStateBridge.nativeCapabilities.first { $0["runtime"] as? String == "opencode" })
        #expect(capability["executable"] as? String == "opencode")
        #expect(capability["release"] as? String == "2.5.1")
        var value = payload()
        var rows = try #require(value["runtimes"] as? [[String: Any]])
        rows[3]["unavailableEvents"] = capability["unavailable"]
        value["runtimes"] = rows
        let row = try HolyCLIReadinessSnapshot.decode(JSONSerialization.data(withJSONObject: value)).runtimes[3]
        #expect(row.title == "OpenCode")
        #expect(row.limitations.count == 2)
        #expect(!row.limitations.contains("Additional native event evidence is unavailable."))
        #expect(row.limitations == [
            "A model change while idle appears after the next request.",
            "Session exit is not reported.",
        ])
    }

    @Test func customConfigurationFollowsEachRuntimesOwnVariables() {
        let home = URL(fileURLWithPath: "/owned/fixture")
        func custom(_ runtime: String, _ environment: [String: String]) -> Bool {
            HolyCLIReadinessService.usesCustomConfiguration(runtime: runtime, environment: environment, home: home)
        }
        #expect(!custom("opencode", [:]))
        #expect(!custom("opencode", ["OPENCODE_CONFIG_DIR": "", "XDG_CONFIG_HOME": "/owned/fixture/.config"]))
        #expect(custom("opencode", ["XDG_CONFIG_HOME": "/owned/elsewhere"]))
        #expect(custom("opencode", ["OPENCODE_CONFIG_DIR": "/owned/fixture/.config/opencode-ohmy"]))
        #expect(!custom("opencode", ["OPENCODE_CONFIG_DIR": "/owned/fixture/.config/opencode", "XDG_CONFIG_HOME": "/owned/elsewhere"]))
        #expect(custom("codex", ["CODEX_HOME": "/owned/elsewhere"]))
        #expect(!custom("codex", ["CLAUDE_CONFIG_DIR": "/owned/elsewhere"]))
        #expect(custom("claude", ["CLAUDE_CONFIG_DIR": "/owned/elsewhere"]))
        #expect(!custom("shoggoth", ["CLAUDE_CONFIG_DIR": "/owned/elsewhere"]))
    }

    @Test func localReadinessManifestRewritesApplicationSupportRelativePathsForHelperCodexAndAntigravity() throws {
        let helper = URL(fileURLWithPath: "/owned/fixture/Library/Application Support/Holy Ghostty/agent-state-hook.sh")
        let manifest = try HolyCLIReadinessService.localReadinessManifest(
            helperURL: helper,
            resourceDirectory: "/owned/fixture/Resources"
        )
        let helperEntry = try #require(manifest["helper"] as? [String: Any])
        #expect(helperEntry["relativePath"] as? String == "Library/Application Support/Holy Ghostty/agent-state-hook.sh")
        let files = try #require(manifest["exactFiles"] as? [[String: Any]])
        let codex = try #require(files.first(where: { $0["id"] as? String == "codex-notify" }))
        #expect(
            codex["relativePath"] as? String
                == "Library/Application Support/Holy Ghostty/" + HolyAgentStateBridge.codexNotifyAdapterFileName
        )
        let antigravity = try #require(files.first(where: { $0["id"] as? String == "antigravity" }))
        #expect(
            antigravity["relativePath"] as? String
                == "Library/Application Support/Holy Ghostty/" + HolyAgentStateBridge.antigravityAdapterFileName
        )
    }
}
