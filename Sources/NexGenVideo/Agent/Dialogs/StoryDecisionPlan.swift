import Foundation
import NexGenEngine

/// The host's question about planned subjects or pictures that the approved story does not name.
struct StoryDecisionPlan: Codable, Equatable, Sendable {
    struct Question: Codable, Equatable, Sendable {
        let topic: StoryEvidenceV1.Decision.Topic
        let subject: String
        let shotID: String
        let obligationID: String
        let value: String?
        let valueKey: String?
        let quote: StoryEvidenceV1.Quote?

        init(topic: StoryEvidenceV1.Decision.Topic, open: StoryContext.Open, value: String? = nil, valueKey: String? = nil,
             quote: StoryEvidenceV1.Quote? = nil) {
            self.topic = topic
            subject = open.subject
            shotID = open.shotID
            obligationID = open.obligationID
            self.value = value
            self.valueKey = valueKey
            self.quote = quote
        }

        func isSame(as other: Self) -> Bool {
            topic == other.topic && valueKey == other.valueKey
                && StoryNameMatcher.normalized(subject) == StoryNameMatcher.normalized(other.subject)
        }

        var label: String {
            switch topic {
            case .object:
                quote.map { String(localized: "\(subject) is not in the story. The AI means: “\($0.text)”") }
                    ?? String(localized: "\(subject) is not in the story.")
            case .name: String(localized: "The plan says “\(subject)”, the image shows “\(value ?? "")”.")
            case .picture: String(localized: "The story does not say what \(subject) shows. The AI wants: “\(value ?? "")”")
            }
        }

        func title(_ answer: StoryEvidenceV1.Decision.Answer) -> String {
            switch (topic, answer) {
            case (.object, .leaveOut): String(localized: "Leave it out")
            case (.object, .keep): String(localized: "Keep it")
            case (.name, .leaveOut): String(localized: "Not the same")
            case (.name, .keep): String(localized: "Same thing")
            case (.picture, .leaveOut): String(localized: "Don't use this picture")
            case (.picture, .keep): String(localized: "Use this picture")
            }
        }
    }

    /// The approved or proposed draft the question is about.
    let draft: CanonicalArtifactReferenceV1
    let draftRevision: Int
    let phase: String
    let questions: [Question]

    init(context: StoryContext, phase: String, questions: [Question]) {
        draft = context.draftReference
        draftRevision = context.draft.header.revision
        self.phase = phase
        self.questions = questions
    }

    private static func sectionID(_ index: Int) -> String { "story-\(index)" }

    var initialSelections: [String: Set<String>] {
        Dictionary(uniqueKeysWithValues: questions.indices.map { (Self.sectionID($0), [StoryEvidenceV1.Decision.Answer.leaveOut.rawValue]) })
    }

    var dialog: AgentDialog {
        let isObject = questions.allSatisfy { $0.topic == .object }
        let title = isObject
            ? (questions.count == 1 ? String(localized: "Leave it out?") : String(localized: "Leave them out?"))
            : String(localized: "Is this right?")
        return AgentDialog(id: UUID().uuidString, title: title, symbol: "text.magnifyingglass",
            intro: isObject && phase == "bible"
                ? String(localized: "Leaving something out reopens Shot Planning once. Finished images stay.") : nil,
            costHint: nil, confirmLabel: String(localized: "Continue"), textField: nil,
            sections: questions.enumerated().map { index, question in
                .init(id: Self.sectionID(index), label: question.label, shortLabel: question.subject,
                    kind: .choices(options: [StoryEvidenceV1.Decision.Answer.leaveOut, .keep].map {
                        .init(id: $0.rawValue, label: question.title($0))
                    }, multiSelect: false), required: true)
            },
            purpose: .storyDecision, storyDecision: self)
    }

    func decisions(from selections: [String: Set<String>], at date: Date = Date()) throws -> [StoryEvidenceV1.Decision] {
        try questions.enumerated().map { index, question in
            guard let selected = selections[Self.sectionID(index)], selected.count == 1,
                  let answer = selected.first.flatMap(StoryEvidenceV1.Decision.Answer.init(rawValue:)) else {
                throw ToolError(String(localized: "Choose an answer for \(question.subject)."))
            }
            return .init(topic: question.topic, subject: question.subject, subjectKey: StoryNameMatcher.normalized(question.subject),
                value: question.value, valueKey: question.valueKey, quote: question.quote, shotID: question.shotID,
                obligationID: question.obligationID, draftRevision: draftRevision, answer: answer,
                decidedAt: ISO8601DateFormatter().string(from: date))
        }
    }

    /// What the agent does with the answer. `removed` are all subjects left out that the draft still contains.
    func agentContext(for decisions: [StoryEvidenceV1.Decision], removed: [StoryContext.Open], reopened: Bool) -> String {
        var lines: [String] = []
        let refused = decisions.filter { $0.topic != .object && $0.answer == .leaveOut }
        if !refused.isEmpty {
            lines.append("Refused: " + refused.map { "\"\($0.value ?? "")\" for \"\($0.subject)\"" }.joined(separator: "; ")
                + ". Do not request that image. Ask the user what it should show instead, or correct the request.")
        }
        if !removed.isEmpty {
            let list = StoryContext.list(removed)
            lines.append(reopened
                ? "The host reopened Shot Planning for one revision. Call write_shot_planning_draft with origin agentRevision and every shot unchanged "
                    + "except: remove \(list) from the obligations and the continuity rows. Then request approval of Shot Planning once. "
                    + "Afterwards update the Bible without them. All finished reference images stay valid: bind their existing paths again and never regenerate them."
                : "Remove \(list) from the obligations and the continuity rows with one write_shot_planning_draft revision, then request approval.")
        }
        if lines.isEmpty { lines.append("The answers are saved. Repeat the same call unchanged; the question does not come back.") }
        return lines.joined(separator: " ")
    }
}
