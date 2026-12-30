import Foundation

/// The one question about the story: what is on an object that the user's own story names and leaves open.
struct StoryDecisionPlan: Codable, Equatable, Sendable {
    struct Question: Codable, Equatable, Sendable {
        let entityID: String
        let name: String
        let idea: String

        var suggestsBlank: Bool { StoryPictureSurface.isBlank(idea) }
    }

    enum Option: String, CaseIterable {
        case idea, blank

        var title: String {
            switch self {
            case .idea: String(localized: "Use this idea")
            case .blank: String(localized: "Leave it blank")
            }
        }
    }

    let questions: [Question]

    /// Nil when no object of the written plan waits for the user.
    init?(_ evidence: StoryEvidenceV2) {
        questions = evidence.gaps(.shotPlanning).filter { $0.reason == .waitsForUser }.compactMap { gap in
            evidence.contents.first { $0.key == StoryNameMatcher.normalized(gap.entityID) }
                .map { Question(entityID: gap.entityID, name: gap.name, idea: $0.shows) }
        }
        if questions.isEmpty { return nil }
    }

    static func sectionID(_ index: Int) -> String { "content-\(index)" }

    private static let dialogID = "story-decision-"

    /// True for what the chat keeps of an answer on this card.
    /// A card opened before 0.8.1 has a plain ID, so only its question keys tell it apart.
    static func isAnswer(_ selection: AgentChoiceRecord.Selection) -> Bool {
        guard let subject = selection.subject, subject.hasPrefix("dialog:") else { return false }
        let id = subject.dropFirst("dialog:".count)
        return id.hasPrefix(dialogID)
            || UUID(uuidString: String(id)) != nil && selection.questionKey?.wholeMatch(of: /content-\d+/) != nil
    }

    var dialog: AgentDialog {
        func title(_ question: Question) -> String { String(localized: "What should “\(question.name)” show?") }
        func suggestion(_ question: Question) -> String {
            question.suggestsBlank ? String(localized: "The AI suggests leaving it blank.") : String(localized: "The AI suggests: “\(question.idea)”")
        }
        let isOne = questions.count == 1
        func section(_ index: Int, _ question: Question) -> AgentDialog.Section {
            let options = Option.allCases.filter { $0 == .blank || !question.suggestsBlank }
            return .init(id: Self.sectionID(index), label: isOne ? suggestion(question) : title(question) + " " + suggestion(question),
                shortLabel: question.name, kind: .choices(options: options.map { .init(id: $0.rawValue, label: $0.title) }, multiSelect: false),
                allowsCustom: true, required: true)
        }
        return AgentDialog(id: Self.dialogID + UUID().uuidString,
            title: isOne ? title(questions[0]) : String(localized: "What should these objects show?"), symbol: "text.magnifyingglass",
            intro: isOne ? String(localized: "The AI needs to know this for its reference image.")
                : String(localized: "The AI needs to know this for its reference images."),
            costHint: nil, confirmLabel: String(localized: "Continue"), textField: nil,
            sections: questions.enumerated().map { section($0.offset, $0.element) },
            purpose: .storyDecision, storyDecision: self)
    }

    func contents(selections: [String: Set<String>], customValues: [String: String], answeredAfter: [UUID]) throws -> [StoryEvidenceV2.Content] {
        try questions.enumerated().map { index, question in
            let written = StoryContext.collapsed(customValues[Self.sectionID(index)] ?? "")
            let chosen = (selections[Self.sectionID(index)] ?? []).compactMap(Option.init(rawValue:))
            guard written.isEmpty ? chosen.count == 1 : chosen.isEmpty else {
                throw ToolError(String(localized: "Choose an answer for \(question.name), or write your own."))
            }
            guard written.count <= StoryContentClaim.maximumLength else {
                throw ToolError(String(localized: "Describe \(question.name) in at most \(StoryContentClaim.maximumLength) characters."))
            }
            let shows = !written.isEmpty ? written : chosen[0] == .idea ? question.idea : StoryEvidenceV2.Content.blank
            return .init(entityID: question.entityID, shows: shows, source: .user, answeredAfter: answeredAfter)
        }
    }
}
