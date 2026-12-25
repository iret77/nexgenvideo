import Foundation

/// Prompts refused by `FinishedPromptGate` that still have their one rewrite.
struct OpenPromptRefusals {
    private struct Entry {
        let id: String
        let source: FinishedPromptGate.Source
        let isAmbiguous: Bool
    }

    private static let limit = 64
    private var entries: [Entry] = []

    mutating func open(source: FinishedPromptGate.Source, isAmbiguous: Bool) -> String {
        let id = "refusal-" + UUID().uuidString.prefix(8).lowercased()
        entries.append(Entry(id: id, source: source, isAmbiguous: isAmbiguous))
        entries.removeFirst(max(0, entries.count - Self.limit))
        return id
    }

    mutating func close(_ id: String?) {
        entries.removeAll { $0.id == id }
    }

    /// Closes the refusal this attempt answers and says whether it was ambiguous: the one named by
    /// `rewriteOf`, or one of the same words sent again.
    mutating func takeAmbiguous(rewriteOf id: String?, source: FinishedPromptGate.Source) -> Bool {
        let answered = entries.filter { $0.id == id || $0.source == source }
        entries.removeAll { $0.id == id || $0.source == source }
        return answered.contains(where: \.isAmbiguous)
    }
}

extension ToolExecutor {
    /// The first refusal goes back to the agent for one rewrite. A rewrite that is still ambiguous becomes a
    /// question to the user in the existing dialog. Neither gives the agent a compile token.
    func refusePrompt(_ review: FinishedPromptGate.Review, source: FinishedPromptGate.Source, rewriteOf: String?,
                      editor: EditorViewModel, origin: ToolCallOrigin) throws -> ToolResult {
        guard case .agent = source else { throw ToolError(review.summary) }
        let wasAmbiguous = openPromptRefusals.takeAmbiguous(rewriteOf: rewriteOf, source: source)
        guard wasAmbiguous, let ambiguity = review.ambiguity else {
            let id = openPromptRefusals.open(source: source, isAmbiguous: review.ambiguity != nil)
            throw ToolError("The prompt was refused; nothing was sent or spent.\n\(review.summary)\n"
                + "Rewrite it once so that only the meant reading is left, then call compile_prompt again with rewriteOf \"\(id)\".")
        }
        if case .externalMCP = origin {
            throw ToolError("The rewrite is still ambiguous; nothing was sent or spent. \(ambiguity.line)\n"
                + "Ask the user which reading is meant, then rewrite the prompt from the answer.")
        }
        let dialog = AgentDialog(
            id: UUID().uuidString,
            title: String(localized: "What do you want to see?"),
            symbol: "questionmark.bubble",
            intro: String(localized: "This wording can be read in two ways: “\(ambiguity.passage)”"),
            costHint: nil,
            confirmLabel: String(localized: "Continue"),
            textField: nil,
            sections: [
                .init(id: "prompt_reading", label: String(localized: "Meaning"),
                      kind: .choices(options: ambiguity.readings.enumerated().map { .init(id: "reading_\($0.offset + 1)", label: $0.element) },
                                     multiSelect: false),
                      allowsCustom: true, required: true),
            ]
        )
        try editor.pipelineAgentHarness.guardAgentDecision(dialog, editor: editor, callerHoldsMutation: true)
        try editor.agentService.presentDialog(dialog, origin: origin)
        return .suspended("The rewrite is still ambiguous, so the host asks the user which reading is meant. STOP — the answer arrives as "
            + "the next user turn. Then rewrite the prompt from that answer and call compile_prompt again; do not generate until then.")
    }
}
