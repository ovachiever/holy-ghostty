// swift-tools-version: 6.0
import PackageDescription
import Foundation

// Compile the real register validators alongside the wire without app startup.
let sourceRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Sources/HolyGhostty")
let includedDirectories = ["Remote", "AgentState", "Database", "Workspace", "Tmux", "Git"]
let agentSources = ["HolyAgentStateEnvelope.swift", "HolyHostStateMirror.swift", "HolyAgentStateBridge.swift", "HolyCodexNotifyConfiguration.swift"]
func excludedFiles(_ directory: String, keeping: [String]) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: sourceRoot.appendingPathComponent(directory).path)
        .filter { !keeping.contains($0) }.map { directory.isEmpty ? $0 : directory + "/" + $0 }
}
let excluded = try excludedFiles("", keeping: includedDirectories)
    + excludedFiles("Remote", keeping: ["HostLink", "PanePool"])
    + excludedFiles("AgentState", keeping: agentSources)
    + excludedFiles("Database", keeping: ["HolyDatabaseModels.swift", "HolyDatabase.swift"])
    + excludedFiles("Workspace", keeping: ["HolyConvergePlanner.swift", "HolyRepairBackoff.swift", "HolySessionMutationBatch.swift"])
    + excludedFiles("Tmux", keeping: ["HolyTmuxModels.swift"])
    + excludedFiles("Git", keeping: ["HolyGitSnapshot.swift"])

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
            exclude: excluded + ["Remote/HostLink/POLICY.md"],
            sources: (try FileManager.default.contentsOfDirectory(atPath: sourceRoot.appendingPathComponent("Remote/HostLink").path))
                .filter { $0.hasSuffix(".swift") }.map { "Remote/HostLink/" + $0 }
                + ["Remote/PanePool/HolySSHPanePool.swift", "Remote/PanePool/HolySSHPaneLaunchQueue.swift"]
                + agentSources.map { "AgentState/" + $0 } + ["Database/HolyDatabaseModels.swift", "Database/HolyDatabase.swift", "Workspace/HolyConvergePlanner.swift", "Workspace/HolyRepairBackoff.swift", "Workspace/HolySessionMutationBatch.swift", "Tmux/HolyTmuxModels.swift", "Git/HolyGitSnapshot.swift"],
            resources: [.copy("Remote/HostLink/holy_host_identity.py"), .copy("Remote/PanePool/holy_ssh_pool.py"), .copy("Remote/HostLink/holy_host_bootstrap.py"), .copy("Remote/HostLink/holy_host_agent.py"), .copy("Remote/HostLink/holy_host_journal.py"), .copy("Remote/HostLink/holy_host_archive.py"), .copy("Remote/HostLink/holy_host_bridge.py"), .copy("Remote/HostLink/holy_host_inspect.zsh"), .copy("Remote/HostLink/holy_host_create.py"), .copy("Remote/HostLink/holy_host_notify.py"), .copy("Remote/HostLink/holy_host_attach.py"), .copy("Remote/HostLink/holy_managed_tmux.conf")]
        ),
        .testTarget(
            name: "HolyHostLinkCoreTests",
            dependencies: ["HolyHostLinkCore"],
            path: "Tests/HostLink",
            exclude: ["test_bootstrap.py", "test_agent.py", "test_journal.py", "test_source_ownership.py", "test_operations.py", "test_board_archive.py", "test_bridge.py", "test_session_operations.py", "test_creation.py", "ssh_fixture.py", "test_pane_pool.py"]
        ),
    ]
)
