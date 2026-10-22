// swift-tools-version: 6.0
import PackageDescription

// Executes the production Host Link boundary code without launching the app.
// The same Swift files are included by Xcode's Sources synchronized group.
let package = Package(
    name: "HolyHostLinkCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "HolyHostLinkCore", targets: ["HolyHostLinkCore"])],
    targets: [
        .target(
            name: "HolyHostLinkCore",
            path: "Sources/HolyGhostty/Remote/HostLink",
            exclude: ["POLICY.md"],
            resources: [.copy("holy_host_bootstrap.py"), .copy("holy_host_agent.py")]
        ),
        .testTarget(
            name: "HolyHostLinkCoreTests",
            dependencies: ["HolyHostLinkCore"],
            path: "Tests/HostLink",
            exclude: ["test_bootstrap.py", "test_agent.py", "test_source_ownership.py", "ssh_fixture.py"]
        ),
    ]
)
