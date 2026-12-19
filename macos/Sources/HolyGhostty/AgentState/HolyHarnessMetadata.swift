import Foundation

/// Native hook evidence for one execution-host process incarnation. This is
/// metadata beside the existing lifecycle register, not another state machine.
/// It is deliberately not restored from the indicator journal: old evidence
/// cannot confirm that a newly opened shell resumed a provider conversation.
struct HolyHarnessMetadata: Equatable, Sendable {
    let source: String
    let conversationID: String
    let owner: String
    let nativeProcessID: Int
    let nativeProcessStart: String
    let observedAtMilliseconds: Int64
    let workingDirectory: String?
    let model: String?
    let effort: String?
    let modelObservedAtMilliseconds: Int64?
    let ended: Bool

    private struct Wire: Decodable {
        let version: Int
        let source: String
        let conversation: String
        let owner: String
        let observed_ms: Int64
        let cwd: String?
        let model: String?
        let effort: String?
        let model_observed_ms: Int64?
        let ended: Bool?
    }

    init?(pane: HolyHostLinkPane) {
        let wire = pane["@holy_harness_metadata_v1"]
        guard !wire.isEmpty, wire.utf8.count <= 12_288,
              let data = Data(base64Encoded: wire),
              let object = try? JSONDecoder().decode(Wire.self, from: data),
              object.version == 1, ["claude", "codex", "gemini", "shoggoth", "opencode", "droid", "cursor", "amp"].contains(object.source),
              object.owner == pane["@holy_hook_owner_v1"], object.observed_ms > 0 else { return nil }
        let source = object.source, conversation = object.conversation, owner = object.owner
        let observed = object.observed_ms
        let fields = owner.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 8, fields[0] == "v1", fields[1] == source,
              fields[2] == pane["pid"], fields[3] == pane["start_time"], fields[4] == pane["pane_pid"],
              fields[7] == conversation,
              let nativePID = Int(fields[5]), nativePID > 1,
              fields[6].count == 24, fields[6].allSatisfy(\.isHexDigit),
              (try? HolyAgentStateEnvelope(source: source, lifecycle: .idle,
                  occurredAtMilliseconds: observed, eventToken: "native-metadata", sessionID: conversation)) != nil,
              pane["pane_dead"] != "1" else { return nil }
        let directory = object.cwd
        if let directory {
            guard directory.hasPrefix("/"), directory.utf8.count <= 4096,
                  !directory.unicodeScalars.contains(where: { $0.value < 32 }) else { return nil }
        }
        let currentModel = object.model
        if let currentModel {
            guard !currentModel.isEmpty, currentModel.utf8.count <= 128,
                  currentModel.range(of: #"\A[A-Za-z0-9 ._+/@:()~\[\]=,-]+\z"#, options: .regularExpression) != nil else { return nil }
        }
        let modelObserved = object.model_observed_ms
        if currentModel != nil {
            guard let modelObserved, modelObserved > 0, modelObserved <= observed else { return nil }
        }
        let qualifier = object.effort
        if let qualifier {
            guard qualifier.range(of: #"^[A-Za-z0-9._:/-]{1,24}$"#, options: .regularExpression) != nil else { return nil }
        }
        guard object.ended != true || (currentModel == nil && modelObserved == nil && qualifier == nil) else { return nil }
        self.source = source
        conversationID = conversation
        self.owner = owner
        nativeProcessID = nativePID
        nativeProcessStart = fields[6]
        observedAtMilliseconds = observed
        workingDirectory = directory
        // Antigravity's existing adapter writes SessionStart state before its
        // pane model, and prompt model before state. The matching live owner
        // above admits that pane evidence without waiting for another event.
        // This register has no model clock, so never invent one for a change.
        let paneModel = pane["@holy_model_label"]
        if source == "gemini", object.ended != true, pane["@holy_model_source"] == "gemini",
           paneModel.utf8.count <= 128,
           paneModel.range(of: #"\A[A-Za-z0-9 ._+/@:()-]+\z"#, options: .regularExpression) != nil {
            model = paneModel
            effort = nil
            modelObservedAtMilliseconds = paneModel == currentModel ? modelObserved : nil
        } else {
            model = currentModel
            effort = qualifier
            modelObservedAtMilliseconds = modelObserved
        }
        ended = object.ended == true
    }

    var identityEnvelope: HolyAgentStateEnvelope? {
        try? .init(source: source, lifecycle: .idle, occurredAtMilliseconds: observedAtMilliseconds,
                   eventToken: "\(observedAtMilliseconds)-identity", sessionID: conversationID, reasonCode: "identity")
    }
}
