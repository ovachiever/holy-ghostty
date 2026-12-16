import Foundation

/// Current native conversation and the exact pane facts the user confirmed.
/// The host compares this token again inside its guarded replacement path.
struct HolyRestoreLiveIdentity: Equatable, Sendable {
    let runtime: HolySessionRuntime
    let conversationID: String
    let rekeyToken: String

    init(runtime: HolySessionRuntime, conversationID: String, rekeyToken: String) {
        self.runtime = runtime
        self.conversationID = conversationID
        self.rekeyToken = rekeyToken
    }

    init?(values: [String: String]) {
        guard let runtime = values["live_runtime"].flatMap(HolySessionRuntime.init(rawValue:)),
              let id = values["live_conversation"], HolyRestoreCommandBuilder.isSafeProviderSessionID(id),
              let token = values["rekey_token"], token.count == 64,
              token.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { return nil }
        self.init(runtime: runtime, conversationID: id, rekeyToken: token)
    }
}

/// Cold-boot restore candidates split by boot event. `fresh` is the most
/// recent cold-boot batch — the sessions this reboot interrupted; `older`
/// is every earlier unrestored interruption. The split is the load-bearing
/// honesty of the whole surface: banners and preselection speak only for
/// `fresh`, while `older` stays reachable but never presumed wanted.
struct HolyCrashRestoreBatch: Equatable {
    var fresh: [HolyArchivedSession]
    var older: [HolyArchivedSession]

    static let empty = HolyCrashRestoreBatch(fresh: [], older: [])

    var isEmpty: Bool { fresh.isEmpty && older.isEmpty }
    var totalCount: Int { fresh.count + older.count }

    /// The fresh rows a human named and would actually miss. Helper shells
    /// Holy titled itself are still restorable, but they never trip the
    /// banner and never inflate its count — see `HolyRestoreProvenance`.
    var freshParents: [HolyArchivedSession] {
        fresh.filter { !HolyRestoreProvenance.isHelperSessionTitle($0.title) }
    }

    var freshParentCount: Int { freshParents.count }
}

/// Provenance heuristics for archived sessions.
///
/// Holy has no parent/child edge in its schema: a sub-agent's helper shell
/// and the human session that spawned it are two peer archived records with
/// nothing linking them. Until a real edge exists, the only reliable
/// discriminator is Holy's own machine-generated adoption title, which ends
/// in the pane's shell suffix plus eight uppercase hex digits — for example
/// `holy-shell-12-shell-EC0053C9`. No human types that.
///
/// This is a HEURISTIC, not a fact. It earns its keep by grouping noise out
/// of the way; it never blocks an action, never hides a row behind anything
/// but one click, and must be replaced by a stored parent id the moment the
/// schema carries one.
enum HolyRestoreProvenance {
    /// The machine-generated adoption-title suffix. Deliberately in ONE
    /// place: the sheet, the selection law, the banner, and the tests all
    /// ask this question here, so the heuristic can be replaced in one edit.
    ///
    /// Uppercase-only by design — the hex comes from a UUID prefix Holy
    /// uppercases, and accepting lowercase would start swallowing
    /// human-written titles.
    static let helperTitlePattern = "-shell-[0-9A-F]{8}$"

    static func isHelperSessionTitle(_ title: String) -> Bool {
        title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .range(of: helperTitlePattern, options: .regularExpression) != nil
    }
}

/// What kind of restore a row can honestly offer. Derived from preflight
/// facts plus a confidence verdict which is law: exact restores, ambiguous
/// asks the user to pick, none is only ever a labeled shell recreate —
/// never called a resume. The confidence comes from global unique
/// assignment across the whole sheet (HolyRestoreAssignment), never from a
/// per-row nearest-timestamp guess.
enum HolyRestoreRowState: Equatable, Sendable {
    /// Assignment was decisive: restore runs the exact resume command for
    /// this provider conversation id, which no other row carries.
    case exactResume(providerSessionID: String)
    /// Assignment found near-tie candidates: the user picks among them
    /// (first-prompt preview + end timestamp) before restoring.
    case ambiguous(candidates: [HolyRestoreResolveCandidate])
    /// A shell-runtime row: recreates cwd and the explicit command only.
    /// RAM, processes, PTY state, and scrollback are gone and never claimed.
    case shellOnly
    /// A provider row whose conversation could not be found (confidence
    /// "none"): offers a labeled shell-only recreate, never a resume.
    case missingHistory
    /// The execution host could not be resolved.
    case wrongHost
    /// The exact tmux target is live without a native identity conflict:
    /// adoption is appropriate, never duplicate creation.
    case alreadyRestored
    /// Never actionable in a batch. Requires a separate destructive confirmation.
    case rekeyRequired(expected: String, observed: HolyRestoreLiveIdentity)
    /// Two rows (or a roster session) target the same tmux identity;
    /// restoring either would hijack or duplicate. User must resolve.
    case conflict(String)
    /// A precondition failed (missing cwd, missing executable, undetermined
    /// liveness, resolver unavailable). Retryable; never silently skipped.
    case blocked(String)

    var isActionable: Bool {
        switch self {
        case .exactResume, .ambiguous, .shellOnly, .alreadyRestored:
            return true
        case .missingHistory, .wrongHost, .conflict, .blocked, .rekeyRequired:
            return false
        }
    }

    /// Why a restore pass left this row alone, for the run record. Every
    /// verdict names itself; a skipped row is never an unexplained gap.
    var skipSummary: String {
        switch self {
        case .exactResume:
            return "exact resume was ready but the pass did not reach it"
        case let .ambiguous(candidates):
            return "\(candidates.count) conversations matched and none was picked"
        case .shellOnly:
            return "shell-only recreate was ready but the pass did not reach it"
        case .missingHistory:
            return "no conversation history was found"
        case .wrongHost:
            return "execution host unresolved"
        case .alreadyRestored:
            return "already live"
        case .rekeyRequired:
            return "live conversation differs from the saved identity; explicit re-key confirmation required"
        case let .conflict(reason):
            return reason
        case let .blocked(reason):
            return reason
        }
    }
}

/// Where a row is in its restore lifecycle. Orthogonal to the row state:
/// the state says what restore is possible, the phase says how far it got.
enum HolyRestoreRowPhase: Equatable, Sendable {
    case pending
    case preflighting
    case ready
    case restoring
    case restored(attached: Bool)
    case existingAttached(attached: Bool)
    case shellRecreated(attached: Bool)
    case unconfirmed(String)
    case failed(String)
}

/// The verified facts preflight gathered for one archived session. Pure data
/// so the row-state mapping is a total function testable without tmux, a
/// filesystem, or the resolve CLI.
struct HolyRestorePreflightContext: Equatable, Sendable {
    /// False when the session's transport is not local (restore v1).
    var hostSupported: Bool
    /// Whether the archived working directory exists on disk. Nil when the
    /// record carries no working directory at all.
    var workingDirectoryExists: Bool?
    var workingDirectory: String?
    /// How the provider executable was discovered — and therefore whether the
    /// restored argv may carry its bare name. `.missing` means every layer
    /// missed. Nil for shell rows, which use the login shell and need no
    /// provider binary.
    var executable: HolyRestoreExecutableDiscovery?
    /// Resolve outcome for provider rows; nil for shell rows.
    var resolveOutcome: HolyRestoreResolveOutcome?
    /// Live probe of the exact persisted tmux identity; nil when the record
    /// carries no complete identity (nothing can be live under that name).
    var liveness: HolyTmuxLiveness?
    /// A roster session or a sibling restore row already owns this identity.
    var conflictReason: String?
    /// Every recorded directory the row could restore into, with the one
    /// chosen and the sources of the ones that no longer exist. Nil only in
    /// contexts built before resolution ran (legacy callers and tests).
    var workingDirectoryResolution: HolyRestoreWorkingDirectoryResolution?
    var expectedConversationID: String?
    var liveIdentity: HolyRestoreLiveIdentity?
    var liveIdentityFailure: String?
}
