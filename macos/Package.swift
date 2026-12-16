// swift-tools-version: 6.0
import PackageDescription
import Foundation

// Compile the real register validators alongside the wire without app startup.
let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let sourceRoot = packageRoot.appendingPathComponent("Sources/HolyGhostty")
let includedDirectories = ["Remote", "AgentState", "Database", "Workspace", "Tmux", "Git", "Restore"]
let agentSources = ["HolyAgentStateEnvelope.swift", "HolyHostStateMirror.swift", "HolyAgentStateBridge.swift", "HolyCodexNotifyConfiguration.swift", "HolyHarnessMetadata.swift"]
let restoreSources = ["HolyBootIdentity.swift", "HolyRestoreLivenessLedger.swift", "HolyRestoreDetachedLiveness.swift"]
func excludedFiles(_ directory: String, keeping: [String]) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: sourceRoot.appendingPathComponent(directory).path)
        .filter { !keeping.contains($0) }.map { directory.isEmpty ? $0 : directory + "/" + $0 }
}
var excluded: [String] = try excludedFiles("", keeping: includedDirectories)
excluded += try excludedFiles("Remote", keeping: ["HostLink", "PanePool"])
excluded += try excludedFiles("AgentState", keeping: agentSources)
excluded += try excludedFiles("Database", keeping: ["HolyDatabaseModels.swift", "HolyDatabase.swift"])
excluded += try excludedFiles("Workspace", keeping: ["HolyConvergePlanner.swift", "HolyRepairBackoff.swift", "HolyObservedWorkerConvergeGate.swift", "HolySessionMutationBatch.swift", "HolyRemoteMouseScrollPacer.swift"])
excluded += try excludedFiles("Tmux", keeping: ["HolyTmuxModels.swift"])
excluded += try excludedFiles("Git", keeping: ["HolyGitSnapshot.swift"])
excluded += try excludedFiles("Restore", keeping: restoreSources)
excluded.append("Remote/HostLink/POLICY.md")

var sources: [String] = try FileManager.default.contentsOfDirectory(atPath: sourceRoot.appendingPathComponent("Remote/HostLink").path)
    .filter { $0.hasSuffix(".swift") }.map { "Remote/HostLink/" + $0 }
sources += ["Remote/PanePool/HolySSHPanePool.swift", "Remote/PanePool/HolySSHPaneLaunchQueue.swift"]
sources += agentSources.map { "AgentState/" + $0 }
sources += [
    "Database/HolyDatabaseModels.swift",
    "Database/HolyDatabase.swift",
    "Workspace/HolyConvergePlanner.swift",
    "Workspace/HolyRepairBackoff.swift",
    "Workspace/HolyObservedWorkerConvergeGate.swift",
    "Workspace/HolySessionMutationBatch.swift",
    "Workspace/HolyRemoteMouseScrollPacer.swift",
    "Tmux/HolyTmuxModels.swift",
    "Git/HolyGitSnapshot.swift",
]
sources += restoreSources.map { "Restore/" + $0 }

let resources: [Resource] = [
    .copy("Remote/HostLink/holy_host_roster.py"),
    .copy("Remote/HostLink/holy_worker_reap_policy.json"),
    .copy("Remote/HostLink/holy_host_reap.py"),
    .copy("Remote/HostLink/holy_host_restore.py"),
    .copy("Remote/HostLink/holy_host_hook.py"),
    .copy("Remote/HostLink/holy_host_antigravity.py"),
    .copy("Remote/HostLink/holy_host_identity.py"),
    .copy("Remote/PanePool/holy_ssh_pool.py"),
    .copy("Remote/HostLink/holy_host_bootstrap.py"),
    .copy("Remote/HostLink/holy_host_agent.py"),
    .copy("Remote/HostLink/holy_host_journal.py"),
    .copy("Remote/HostLink/holy_host_archive.py"),
    .copy("Remote/HostLink/holy_host_bridge.py"),
    .copy("Remote/HostLink/holy_host_inspect.zsh"),
    .copy("Remote/HostLink/holy_host_create.py"),
    .copy("Remote/HostLink/holy_host_notify.py"),
    .copy("Remote/HostLink/holy_host_attach.py"),
    .copy("Remote/HostLink/holy_managed_tmux.conf"),
]

let testExcluded: [String] = try FileManager.default.contentsOfDirectory(atPath: packageRoot.appendingPathComponent("Tests/HostLink").path)
    .filter { !$0.hasSuffix(".swift") }

// Executes the production Host Link boundary code without launching the app.
// The same Swift files are included by Xcode's Sources synchronized group.
let package = Package(
    name: "HolyHostLinkCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "HolyHostLinkCore", targets: ["HolyHostLinkCore"])],
    targets: [
        .target(
            name: "HolyHostLinkCore",
            path: "Sources/HolyGhostty",
            exclude: excluded,
            sources: sources,
            resources: resources
        ),
        .testTarget(
            name: "HolyHostLinkCoreTests",
            dependencies: ["HolyHostLinkCore"],
            path: "Tests/HostLink",
            exclude: testExcluded
        ),
    ]
)
