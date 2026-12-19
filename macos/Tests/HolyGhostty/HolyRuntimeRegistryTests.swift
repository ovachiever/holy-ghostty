import Foundation
import Testing
@testable import Ghostty

struct HolyRuntimeRegistryTests {
    @Test func everyRuntimeHasExactlyOneDescriptor() {
        #expect(Set(HolyRuntimeRegistry.all.map(\.runtime)) == Set(HolySessionRuntime.allCases))
        #expect(HolyRuntimeRegistry.all.count == HolySessionRuntime.allCases.count)
        #expect(HolySessionRuntime.rosterOrder == [.antigravity, .claude, .codex, .droid, .cursor, .amp, .shoggoth, .opencode, .shell])
        #expect(HolyRuntimeRegistry.spec(for: .cursor).executableAliases == ["cursor-agent", "agent"])
        #expect(HolyRuntimeRegistry.spec(for: .droid).fullDisplayName == "Factory Droid")
    }

    @Test func exactResumePreservesThreadIdentityAndPinsExecutable() {
        let id = "T-019b98e0-28ca-75b8-aa47-b6b33d81ed69"
        #expect(HolyRestoreCommandBuilder.isSafeProviderSessionID(id))
        for (runtime, expected) in [(HolySessionRuntime.droid, ["droid", "--resume", id]),
                                    (.cursor, ["cursor-agent", "--resume", id]),
                                    (.amp, ["amp", "--no-ide", "threads", "continue", id])] {
            #expect(HolyRestoreCommandBuilder.resumeArguments(runtime: runtime, providerSessionID: id) == expected)
            #expect(HolyRestoreCommandBuilder.resumeArguments(runtime: runtime, providerSessionID: id,
                executablePath: "/fixture/tool") == ["/fixture/tool"] + expected.dropFirst())
            for invalid in ["", "id; echo bad", "a\nb", "$(command)"] {
                #expect(HolyRestoreCommandBuilder.resumeArguments(runtime: runtime, providerSessionID: invalid) == nil)
            }
        }
        #expect(HolyRestoreCommandBuilder.resumeArguments(runtime: .shell, providerSessionID: id) == nil)
        #expect(HolyRestoreCommandBuilder.resumeArguments(runtime: .antigravity, providerSessionID: id) == nil)
    }

    @Test func cursorAliasNeedsAnOwnedExecutablePath() {
        for command in ["cursor-agent", "exec '/custom dir/cursor-agent' --resume id",
                        "/Users/fixture/.local/share/cursor-agent/versions/2026.12.15/agent --resume id"] {
            #expect(HolyRuntimeRegistry.runtime(invokedCommand: command) == .cursor)
        }
        for command in ["agent", "/usr/bin/agent --model claude", "echo cursor-agent", "cat /tmp/droid",
                        "node script.js amp", "We discussed Factory Droid", "echo '/a/cursor-agent'"] {
            #expect(HolyRuntimeRegistry.runtime(invokedCommand: command) == nil)
        }
        #expect(HolyRuntimeRegistry.runtime(invokedCommand: "droid --model claude") == .droid)
        #expect(HolyRuntimeRegistry.runtime(invokedCommand: "amp --model anthropic/claude") == .amp)
    }

    @Test func newRuntimesDoNotClaimUnimplementedWakeChannelsOrScrubCredentials() {
        for runtime in [HolySessionRuntime.droid, .cursor, .amp] {
            #expect(HolyRuntimeRegistry.spec(for: runtime).wakeChannel == .none)
            #expect(!HolyCoordWakeReadinessPolicy.inboxRuntimes.contains(runtime))
            #expect(!HolyCoordWakeReadinessPolicy.reloadRuntimes.contains(runtime))
        }
        #expect(Set(HolyRuntimeRegistry.sessionIdentityEnvironmentKeys) == Set([
            "DROID_SESSION_ID", "FACTORY_SESSION_ID", "CURSOR_SESSION_ID", "AMP_THREAD_ID", "AMP_CURRENT_THREAD_ID",
        ]))
        #expect(!HolyRuntimeRegistry.sessionIdentityEnvironmentKeys.contains { $0.hasSuffix("API_KEY") })
    }

    @Test func executableSearchIncludesProviderInstallersWithoutGenericAgentSearch() {
        for (name, directory) in [("droid", ".factory/bin"), ("cursor-agent", ".local/share/cursor-agent"), ("amp", ".amp/bin")] {
            let candidates = HolyRestoreExecutableSearch.wellKnownCandidates(name: name, home: "/fixture", nvmVersionDirectoryNames: [])
            #expect(candidates.contains("/fixture/\(directory)/\(name)"))
            #expect(candidates.allSatisfy { ($0 as NSString).lastPathComponent == name })
        }
    }
}
