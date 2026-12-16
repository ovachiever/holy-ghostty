import AppKit
import Cocoa
import Darwin
import GhosttyKit

// launchd GUI processes may start with only 256 descriptors. Raise the soft
// limit before Ghostty, terminal surfaces, or child processes allocate them.
var fileLimit = rlimit()
if getrlimit(RLIMIT_NOFILE, &fileLimit) == 0 {
    let desired = min(rlim_t(65_536), fileLimit.rlim_max)
    if fileLimit.rlim_cur < desired {
        fileLimit.rlim_cur = desired
        if setrlimit(RLIMIT_NOFILE, &fileLimit) != 0 {
            FileHandle.standardError.write(Data("Holy Ghostty: setrlimit(RLIMIT_NOFILE) failed (errno \(errno))\n".utf8))
        }
    }
} else {
    FileHandle.standardError.write(Data("Holy Ghostty: getrlimit(RLIMIT_NOFILE) failed (errno \(errno))\n".utf8))
}

#if DEBUG
// Set this before NSApplicationMain: applicationDidFinishLaunching is too
// late to prevent the test host's launch from taking the operator's focus.
if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
    NSApplication.shared.setActivationPolicy(.accessory)
    let environment = ProcessInfo.processInfo.environment
    if let path = environment["HOLY_TEST_PASTEBOARD_AUDIT_PATH"]
        ?? environment["TEST_RUNNER_HOLY_TEST_PASTEBOARD_AUDIT_PATH"] {
        do {
            try HolyTestPasteboardAudit.start(path: path)
        } catch {
            FileHandle.standardError.write(Data("HOLY_PASTEBOARD_AUDIT_ERROR: startup\n".utf8))
            exit(1)
        }
    }
}
#endif

// Initialize Ghostty global state. We do this once right away because the
// CLI APIs require it and it lets us ensure it is done immediately for the
// rest of the app.
if ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) != GHOSTTY_SUCCESS {
    Ghostty.logger.critical("ghostty_init failed")

    // We also write to stderr if this is executed from the CLI or zig run
    switch Ghostty.launchSource {
    case .cli, .zig_run:
        let stderrHandle = FileHandle.standardError
        stderrHandle.write(
            "Holy Ghostty failed to initialize! If you're executing Ghostty from the command line\n" +
            "then this is usually because an invalid action or multiple actions were specified.\n" +
            "Actions start with the `+` character.\n\n" +
            "View all available actions by running `ghostty +help`.\n")
        exit(1)

    case .app:
        // For the app we exit immediately. We should handle this case more
        // gracefully in the future.
        exit(1)
    }
}

// This will run the CLI action and exit if one was specified. A CLI
// action is a command starting with a `+`, such as `ghostty +boo`.
ghostty_cli_try_action()

_ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
