// Read-only sampler. Clipboard bytes exist only in memory while hashing pbpaste.
import AppKit
import CryptoKit
import Foundation

func sample() throws {
    let started = Date().timeIntervalSince1970
    let before = NSPasteboard.general.changeCount
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pbpaste")
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    var digest = SHA256()
    while let data = try pipe.fileHandleForReading.read(upToCount: 65_536), !data.isEmpty {
        digest.update(data: data)
    }
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw NSError(domain: "pbpaste", code: Int(process.terminationStatus))
    }
    let after = NSPasteboard.general.changeCount
    let row: [String: Any] = [
        "started_unix": started, "finished_unix": Date().timeIntervalSince1970,
        "change_count_before": before, "change_count_after": after,
        "sha256": digest.finalize().map { String(format: "%02x", $0) }.joined(),
        "stable_read": before == after,
    ]
    let data = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
    try FileHandle.standardOutput.write(contentsOf: data + Data([10]))
}

do {
    repeat {
        try autoreleasepool { try sample() }
        if CommandLine.arguments.contains("--once") { break }
        Thread.sleep(forTimeInterval: 1)
    } while true
} catch {
    // Never include an error's data or a clipboard value in the diagnostic.
    FileHandle.standardError.write(Data("pasteboard sampler failed\n".utf8))
    exit(1)
}
