import Foundation
import OSLog

actor HolyGitClient {
    static let shared = HolyGitClient()
    private static let cacheTTL: TimeInterval = 4.0
    static let maxExpandedStatusLines = 500

    private struct CacheKey: Hashable {
        let transportKey: String
        let path: String
    }

    private struct CachedSnapshot {
        let snapshot: HolyGitSnapshot?
        let fetchedAt: Date
    }

    private var cacheByPath: [CacheKey: CachedSnapshot] = [:]
    private var worktreeByDirectory: [CacheKey: String] = [:]
    private var inFlight: [CacheKey: Task<HolyGitSnapshot?, Never>] = [:]

    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "org.holyghostty.app",
        category: "HolyGitClient"
    )

    func snapshot(for directory: String?, transport: HolySessionTransportSpec = .local) async -> HolyGitSnapshot? {
        guard let directory = directory?.holyTrimmed, !directory.isEmpty else {
            return nil
        }

        let normalizedTransport = transport.normalized
        let transportKey = Self.transportCacheKey(for: normalizedTransport)
        let dirKey = CacheKey(transportKey: transportKey, path: directory)
        let now = Date()

        if let cached = cacheByPath[dirKey], now.timeIntervalSince(cached.fetchedAt) < Self.cacheTTL {
            return cached.snapshot
        }
        if let knownWorktree = worktreeByDirectory[dirKey] {
            let worktreeKey = CacheKey(transportKey: transportKey, path: knownWorktree)
            if let cached = cacheByPath[worktreeKey], now.timeIntervalSince(cached.fetchedAt) < Self.cacheTTL {
                return cached.snapshot
            }
            if let existing = inFlight[worktreeKey] {
                let result = await existing.value
                guard !Task.isCancelled else { return nil }
                return result
            }
        }
        if let existing = inFlight[dirKey] {
            let result = await existing.value
            guard !Task.isCancelled else { return nil }
            return result
        }

        let task = Task<HolyGitSnapshot?, Never> {
            switch normalizedTransport.kind {
            case .local:
                return await self.localSnapshot(for: directory)
            case .ssh:
                return await self.remoteSnapshot(for: directory, transport: normalizedTransport)
            }
        }
        inFlight[dirKey] = task
        let result = await task.value
        inFlight.removeValue(forKey: dirKey)

        let stamped = CachedSnapshot(snapshot: result, fetchedAt: Date())
        if let result {
            cacheByPath[dirKey] = stamped
            let worktreeKey = CacheKey(transportKey: transportKey, path: result.worktreePath)
            cacheByPath[worktreeKey] = stamped
            worktreeByDirectory[dirKey] = result.worktreePath
        } else if normalizedTransport.kind == .local {
            cacheByPath[dirKey] = stamped
        }

        if cacheByPath.count > 256 {
            let cutoff = Date().addingTimeInterval(-Self.cacheTTL * 4)
            cacheByPath = cacheByPath.filter { $0.value.fetchedAt >= cutoff }
        }

        guard !Task.isCancelled else { return nil }
        return result
    }

    private static func transportCacheKey(for transport: HolySessionTransportSpec) -> String {
        switch transport.kind {
        case .local:
            return "local"
        case .ssh:
            return "ssh:" + (transport.sshDestination?.holyTrimmed.lowercased() ?? "")
        }
    }

    private func localSnapshot(for directory: String) async -> HolyGitSnapshot? {
        guard let revParseResult = await runGit(arguments: ["-C", directory, "rev-parse", "--path-format=absolute", "--show-toplevel", "--git-common-dir"]),
              revParseResult.exitCode == 0 else {
            return nil
        }
        let revLines = revParseResult.stdout.split(whereSeparator: \.isNewline).map { String($0).holyTrimmed }.filter { !$0.isEmpty }
        guard revLines.count >= 2,
              let normalStatus = await runGit(arguments: ["-C", directory, "status", "--porcelain=v1", "--branch", "--untracked-files=normal"]),
              normalStatus.exitCode == 0 else {
            return nil
        }
        let worktreePath = revLines[0]
        let commonGitDirectory = revLines[1]
        var statusOutput = normalStatus.stdout
        let normalFileLines = statusOutput.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("## ") }
        let hasUntrackedDirectory = normalFileLines.contains { line in
            line.hasPrefix("?? ") && (line.hasSuffix("/") || line.hasSuffix("/\""))
        }
        if hasUntrackedDirectory,
           normalFileLines.count <= Self.maxExpandedStatusLines,
           let expandedStatus = await runGit(arguments: ["-C", directory, "status", "--porcelain=v1", "--branch", "--untracked-files=all"]),
           expandedStatus.exitCode == 0 {
            let expandedCount = expandedStatus.stdout.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("## ") }.count
            if expandedCount <= Self.maxExpandedStatusLines {
                statusOutput = expandedStatus.stdout
            }
        }

        return parseStatusOutput(
            statusOutput,
            repositoryRoot: repositoryRoot(from: commonGitDirectory, fallback: worktreePath),
            worktreePath: worktreePath,
            commonGitDirectory: commonGitDirectory
        )
    }

    private func remoteSnapshot(for directory: String, transport: HolySessionTransportSpec) async -> HolyGitSnapshot? {
        guard let destination = transport.sshDestination?.holyTrimmed.nilIfEmpty else { return nil }
        do {
            let result = try await HolyHostLinkHostsAdapter.routes.perform(route: destination, operation: .init(
                kind: .gitSnapshot, arguments: ["directory": directory], budgetMilliseconds: 30_000))
            let worktree = try result.require("worktree")
            let common = try result.require("common_directory")
            return parseStatusOutput(try result.require("status"),
                repositoryRoot: repositoryRoot(from: common, fallback: worktree),
                worktreePath: worktree, commonGitDirectory: common)
        } catch {
            logger.error("Host Link git read failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func runGit(arguments: [String]) async -> HolyGitCommandResult? {
        guard !Task.isCancelled else { return nil }
        do {
            return try await HolyGitProcess.run(arguments: arguments)
        } catch {
            logger.error("Local git read failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func parseStatusOutput(
        _ output: String,
        repositoryRoot: String,
        worktreePath: String,
        commonGitDirectory: String
    ) -> HolyGitSnapshot {
        var branch = ""
        var upstreamBranch: String?
        var isDetachedHead = false
        var aheadCount = 0
        var behindCount = 0
        var stagedCount = 0
        var unstagedCount = 0
        var untrackedCount = 0
        var conflictedCount = 0
        var changedFiles: [HolyGitFileChange] = []
        let hasProvisionedZpcSymlink: Bool = {
            let zpcPath = (worktreePath as NSString).appendingPathComponent(".zpc")
            return (try? FileManager.default.attributesOfItem(atPath: zpcPath)[.type] as? FileAttributeType) == .typeSymbolicLink
        }()

        for line in output.split(whereSeparator: \.isNewline).map(String.init) {
            guard !line.isEmpty else { continue }

            if line.hasPrefix("## ") {
                let header = parseBranchHeader(line)
                branch = header.branch
                upstreamBranch = header.upstreamBranch
                isDetachedHead = header.isDetachedHead
                aheadCount = header.aheadCount
                behindCount = header.behindCount
                continue
            }

            if line.hasPrefix("?? ") {
                let untrackedPath = normalizedPath(from: String(line.dropFirst(3)))
                if hasProvisionedZpcSymlink,
                   untrackedPath == ".zpc" || untrackedPath.hasPrefix(".zpc/") {
                    continue
                }
                untrackedCount += 1
                changedFiles.append(
                    HolyGitFileChange(
                        path: untrackedPath,
                        category: .untracked,
                        stagedStatus: "?",
                        unstagedStatus: "?"
                    )
                )
                continue
            }

            guard line.count >= 3 else { continue }

            let staged = String(line.prefix(1))
            let unstaged = String(line.dropFirst().prefix(1))
            let path = normalizedPath(from: String(line.dropFirst(3)))
            let conflict = isConflict(staged: staged, unstaged: unstaged)

            if conflict {
                conflictedCount += 1
            } else {
                if staged != " " {
                    stagedCount += 1
                }
                if unstaged != " " {
                    unstagedCount += 1
                }
            }

            changedFiles.append(
                HolyGitFileChange(
                    path: path,
                    category: category(staged: staged, unstaged: unstaged, conflict: conflict, path: path),
                    stagedStatus: staged,
                    unstagedStatus: unstaged
                )
            )
        }

        return HolyGitSnapshot(
            repositoryRoot: repositoryRoot,
            worktreePath: worktreePath,
            commonGitDirectory: commonGitDirectory,
            branch: branch,
            upstreamBranch: upstreamBranch,
            isDetachedHead: isDetachedHead,
            aheadCount: aheadCount,
            behindCount: behindCount,
            stagedCount: stagedCount,
            unstagedCount: unstagedCount,
            untrackedCount: untrackedCount,
            conflictedCount: conflictedCount,
            changedFiles: changedFiles
        )
    }

    private func repositoryRoot(from commonGitDirectory: String, fallback worktreePath: String) -> String {
        let commonURL = URL(fileURLWithPath: commonGitDirectory)

        if commonURL.lastPathComponent == ".git" {
            return commonURL.deletingLastPathComponent().path
        }

        return worktreePath
    }

    private func parseBranchHeader(_ line: String) -> HolyGitBranchHeader {
        let rawHeader = String(line.dropFirst(3)).holyTrimmed

        if rawHeader.hasPrefix("No commits yet on ") {
            return .init(
                branch: String(rawHeader.dropFirst("No commits yet on ".count)),
                upstreamBranch: nil,
                isDetachedHead: false,
                aheadCount: 0,
                behindCount: 0
            )
        }

        var branchSegment = rawHeader
        var upstreamBranch: String?
        var statusSegment: String?

        if let range = rawHeader.range(of: "...") {
            branchSegment = String(rawHeader[..<range.lowerBound])
            let remainder = String(rawHeader[range.upperBound...]).holyTrimmed
            if let bracketRange = remainder.range(of: " [") {
                upstreamBranch = String(remainder[..<bracketRange.lowerBound]).holyTrimmed.nilIfEmpty
                statusSegment = String(remainder[bracketRange.lowerBound...]).holyTrimmed.nilIfEmpty
            } else {
                upstreamBranch = remainder.nilIfEmpty
            }
        } else if let bracketRange = rawHeader.range(of: " [") {
            branchSegment = String(rawHeader[..<bracketRange.lowerBound])
            statusSegment = String(rawHeader[bracketRange.lowerBound...]).holyTrimmed.nilIfEmpty
        }

        let isDetachedHead = branchSegment == "HEAD" || branchSegment.contains("detached") || branchSegment.contains("no branch")
        let statusBody = statusSegment?
            .trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
            .holyTrimmed

        var aheadCount = 0
        var behindCount = 0

        for component in statusBody?.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) ?? [] {
            if component.hasPrefix("ahead ") {
                aheadCount = Int(component.dropFirst("ahead ".count)) ?? 0
            } else if component.hasPrefix("behind ") {
                behindCount = Int(component.dropFirst("behind ".count)) ?? 0
            }
        }

        return .init(
            branch: isDetachedHead ? "" : branchSegment.holyTrimmed,
            upstreamBranch: upstreamBranch,
            isDetachedHead: isDetachedHead,
            aheadCount: aheadCount,
            behindCount: behindCount
        )
    }

    private func normalizedPath(from rawPath: String) -> String {
        let renamedTarget = rawPath.components(separatedBy: " -> ").last ?? rawPath
        let trimmed = renamedTarget.holyTrimmed

        guard trimmed.hasPrefix("\""), trimmed.hasSuffix("\""), trimmed.count >= 2 else {
            return trimmed
        }

        return String(trimmed.dropFirst().dropLast())
            .replacingOccurrences(of: "\\\"", with: "\"")
    }

    private func isConflict(staged: String, unstaged: String) -> Bool {
        staged == "U" || unstaged == "U" || (staged == "A" && unstaged == "A") || (staged == "D" && unstaged == "D")
    }

    private func category(
        staged: String,
        unstaged: String,
        conflict: Bool,
        path: String
    ) -> HolyGitFileChangeCategory {
        if conflict {
            return .conflicted
        }

        if staged == "?" && unstaged == "?" {
            return .untracked
        }

        if path.contains(" -> ") || staged == "R" || unstaged == "R" {
            return .renamed
        }

        let signal = unstaged != " " ? unstaged : staged

        switch signal {
        case "A":
            return .added
        case "M":
            return .modified
        case "D":
            return .deleted
        case "R":
            return .renamed
        case "C":
            return .copied
        case "T":
            return .typeChanged
        default:
            return .unknown
        }
    }

    private func posixQuote(_ value: String) -> String {
        if value.isEmpty {
            return "''"
        }

        let escaped = value.replacingOccurrences(of: "'", with: "'\"'\"'")
        return "'\(escaped)'"
    }
}

struct HolyGitCommandResult {
    let stdout: String
    let stderr: String
    let exitCode: Int32
}

private struct HolyGitBranchHeader {
    let branch: String
    let upstreamBranch: String?
    let isDetachedHead: Bool
    let aheadCount: Int
    let behindCount: Int
}

private extension String {
    var holyTrimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
