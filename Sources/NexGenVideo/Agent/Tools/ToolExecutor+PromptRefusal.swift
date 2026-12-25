import Foundation

/// Prompts refused by `FinishedPromptGate` that still have their one rewrite.
struct OpenPromptRefusals {
    private struct Entry {
        let id: String
        let source: FinishedPromptGate.Source
    }

    private static let limit = 64
    private var entries: [Entry] = []

    mutating func open(source: FinishedPromptGate.Source) -> String {
        let id = "refusal-" + UUID().uuidString.prefix(8).lowercased()
        entries.append(Entry(id: id, source: source))
        entries.removeFirst(max(0, entries.count - Self.limit))
        return id
    }

    mutating func close(_ id: String?) {
        entries.removeAll { $0.id == id }
    }

    /// Closes the refusal this attempt answers and says whether there was one: the one named by `rewriteOf`,
    /// or one of the same words sent again. Its one rewrite is then used.
    mutating func take(rewriteOf id: String?, source: FinishedPromptGate.Source) -> Bool {
        let open = entries.count
        entries.removeAll { $0.id == id || $0.source == source }
        return entries.count < open
    }
}

extension ToolExecutor {
    /// The first refusal goes back to the agent for one rewrite. A rewrite that is still ambiguous becomes a
    /// question to the user in the existing dialog; any other rewrite that still fails ends here. None of them
    /// gives the agent a compile token.
    func refusePrompt(_ review: FinishedPromptGate.Review, source: FinishedPromptGate.Source, rewriteOf: String?,
                      editor: EditorViewModel, origin: ToolCallOrigin) throws -> ToolResult {
        guard case .agent = source else { throw ToolError(review.summary) }
        guard openPromptRefusals.take(rewriteOf: rewriteOf, source: source) else {
            let id = openPromptRefusals.open(source: source)
            throw ToolError("The prompt was refused; nothing was sent or spent.\n\(review.summary)\n"
                + "Rewrite it once so that only the meant reading is left, then call compile_prompt again with rewriteOf \"\(id)\".")
        }
        guard let ambiguity = review.ambiguity else {
            throw ToolError("The rewrite was refused too; nothing was sent or spent.\n\(review.summary)\n"
                + "Do not compile it again now. Tell the user in one sentence what is still wrong and wait for the answer.")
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
