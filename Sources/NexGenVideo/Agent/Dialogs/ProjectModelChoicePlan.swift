import Foundation

/// A host-built choice of the model for one task: this generation only, or the project's preferred model.
struct ProjectModelChoicePlan: Codable, Equatable, Sendable {
    static let modelSection = "model"
    static let scopeSection = "scope"

    enum Scope: String, Codable, Sendable, CaseIterable {
        case thisTime = "this_time"
        case always

        var label: String {
            switch self {
            case .thisTime: String(localized: "This Time Only")
            case .always: String(localized: "Always in This Project")
            }
        }
    }

    struct Decision: Equatable, Sendable {
        let modelID: String
        let scope: Scope
    }

    let task: GenerationTask
    /// Internal catalog model IDs in the order offered.
    let modelIDs: [String]
    let proposedID: String
    /// The model the task uses now, marked in the choice.
    let currentID: String?

    var initialSelections: [String: Set<String>] {
        [Self.modelSection: [proposedID], Self.scopeSection: [Scope.thisTime.rawValue]]
    }

    func dialog(reason: String, displayName: (String) -> String) -> AgentDialog {
        let models = modelIDs.map { id in
            let name = displayName(id)
            return AgentDialog.Choice(
                id: id,
                label: id == currentID ? String(localized: "\(name) (current)") : name,
                shortLabel: name
            )
        }
        let scopes = Scope.allCases.map { AgentDialog.Choice(id: $0.rawValue, label: $0.label) }
        return AgentDialog(
            id: UUID().uuidString,
            title: String(localized: "Choose a model for \(task.sectionTitle)"),
            symbol: "square.stack.3d.up",
            intro: reason,
            costHint: nil,
            confirmLabel: String(localized: "Use Model"),
            textField: nil,
            sections: [
                .init(id: Self.modelSection, label: String(localized: "Model"), kind: .choices(options: models, multiSelect: false)),
                .init(id: Self.scopeSection, label: String(localized: "Use"), kind: .choices(options: scopes, multiSelect: false)),
            ],
            purpose: .modelChoice,
            modelChoice: self
        )
    }

    func decision(from selections: [String: Set<String>]) throws -> Decision {
        guard let models = selections[Self.modelSection], models.count == 1,
              let modelID = models.first, modelIDs.contains(modelID) else {
            throw ToolError(String(localized: "Choose a model."))
        }
        guard let scopes = selections[Self.scopeSection], scopes.count == 1,
              let scope = scopes.first.flatMap(Scope.init(rawValue:)) else {
            throw ToolError(String(localized: "Choose whether to use it this time only or always in this project."))
        }
        return Decision(modelID: modelID, scope: scope)
    }

    @MainActor
    func apply(_ decision: Decision, editor: EditorViewModel) {
        guard decision.scope == .always else { return }
        editor.setPreferredModel(decision.modelID, for: task)
    }

    /// "This Time Only" holds the model for the next generation of the task in the chat session that asked.
    func oneTimeChoice(for decision: Decision, sessionID: UUID?) -> OneTimeModelChoice? {
        guard decision.scope == .thisTime, let sessionID else { return nil }
        return OneTimeModelChoice(sessionID: sessionID, task: task, modelID: decision.modelID)
    }

    func agentContext(for decision: Decision) -> String {
        let model = ModelCatalog.deriveLogicalId(decision.modelID)
        switch decision.scope {
        case .thisTime:
            return "Use model \(model) for this \(task.rawValue) generation only. The project's preferred model is unchanged."
        case .always:
            return "Model \(model) is now this project's preferred model for \(task.rawValue), and list_models returns it "
                + "first. Use it for this generation."
        }
    }
}

/// A model the user chose "This Time Only": a generation of its task in its chat session uses it once.
struct OneTimeModelChoice: Equatable, Sendable {
    let sessionID: UUID
    let task: GenerationTask
    let modelID: String
    /// The generation job that uses it until the job's result: success ends the choice, a failure, decline or
    /// cancellation releases it for the retry. Other jobs meanwhile route as usual.
    var reservedBy: UUID?
}

/// One generation job: a generation tool call, or one entry of a generation batch.
@MainActor
final class OneTimeModelJob {
    @TaskLocal static var current: OneTimeModelJob?
    let id = UUID()
    /// A spend approval or a generation batch took the job over and settles it with the run's result.
    var isHandedOff = false
}
