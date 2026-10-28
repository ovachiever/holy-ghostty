import Foundation
import Testing
@testable import Ghostty

// 2026-10-28: Board opened from a shell created at ~/Custom-Coding and moved
// into holy-ghostty ran `agent-do manna state --json` in the umbrella root,
// which has no board ("Storage not initialized"), then fell back to the
// estate. manna reads `.manna` in its working directory only, so the board
// root has to be the nearest directory that holds one.

@Suite
struct HolyMannaBoardContextTests {
    private let boards: Set<String> = ["/work/holy-ghostty", "/work/agent-do"]

    private func exists(_ directory: String) -> Bool {
        boards.contains(directory)
    }

    @Test func paneInsideABoardResolvesToThatBoard() {
        let root = HolyMannaBoardContext.boardRoot(
            repositoryRoot: nil,
            workingDirectory: "/work/holy-ghostty/macos/Sources",
            isRemote: false,
            boardExists: exists
        )
        #expect(root == "/work/holy-ghostty")
    }

    @Test func repositoryRootWithABoardWinsOverTheDirectory() {
        let root = HolyMannaBoardContext.boardRoot(
            repositoryRoot: "/work/holy-ghostty",
            workingDirectory: "/work/holy-ghostty/macos",
            isRemote: false,
            boardExists: exists
        )
        #expect(root == "/work/holy-ghostty")
    }

    @Test func noBoardAnywhereKeepsTheOldRootSoTheEstateStillAnswers() {
        let root = HolyMannaBoardContext.boardRoot(
            repositoryRoot: nil,
            workingDirectory: "/work",
            isRemote: false,
            boardExists: exists
        )
        #expect(root == "/work")

        let repositoryWithoutBoard = HolyMannaBoardContext.boardRoot(
            repositoryRoot: "/work/notes",
            workingDirectory: "/work/notes/drafts",
            isRemote: false,
            boardExists: exists
        )
        #expect(repositoryWithoutBoard == "/work/notes")
    }

    @Test func remotePathsPassThroughUnprobed() {
        let root = HolyMannaBoardContext.boardRoot(
            repositoryRoot: nil,
            workingDirectory: "/Users/remote/Custom-Coding/holy-ghostty/macos",
            isRemote: true,
            boardExists: { _ in
                Issue.record("a remote session's directories are never probed locally")
                return true
            }
        )
        #expect(root == "/Users/remote/Custom-Coding/holy-ghostty/macos")
    }

    @Test func nearestBoardStopsAtTheFileSystemRoot() {
        #expect(HolyMannaBoardContext.nearestBoard(from: "/", boardExists: { _ in false }) == nil)
        #expect(HolyMannaBoardContext.nearestBoard(from: "/a/b/c", boardExists: { $0 == "/a" }) == "/a")
    }

    @Test func theLiveRepositoryHoldsABoardAndItsSubdirectoriesDoNot() throws {
        // Receipt for the rule itself, against this checkout.
        let here = URL(fileURLWithPath: #filePath)
        let repository = here.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().path
        try #require(HolyMannaBoardContext.localBoardExists(repository))
        #expect(!HolyMannaBoardContext.localBoardExists(repository + "/macos"))
        #expect(HolyMannaBoardContext.nearestBoard(
            from: repository + "/macos/Tests",
            boardExists: HolyMannaBoardContext.localBoardExists
        ) == repository)
    }
}
