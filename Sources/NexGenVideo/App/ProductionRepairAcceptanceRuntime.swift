import Foundation
import NexGenEngine

@MainActor
final class ProductionRepairAcceptanceRuntime: AgentRuntimeAdapter {
    let descriptor = AgentBackend.claudeCode.runtimeDescriptor(toolNames: ["write_treatment", "write_shotlist"], providerExtensions: [])
    private(set) var state: AgentRuntimeState = .idle
    private(set) var completedCalls = 0
    /// The last refusal of the armed turn or of its tool, in its own words.
    private(set) var failure: String?
    private var session: AgentRuntimeSessionRequest?
    private var next: (tool: String, json: String, text: String)?
    private var task: Task<Void, Never>?

    func service() -> AgentService {
        AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
            runtimeAdapterFactory: { _ in self }, runtimeReadinessOverride: { nil })
    }

    func arm(_ json: String, expectedText: String, tool: String = "write_treatment") {
        next = (tool, json, expectedText); failure = nil
    }
    func start(_ request: AgentRuntimeSessionRequest) throws {
        guard WorkspaceUIAcceptance.isRequested, request.hostContext.pack == nil else { throw GateBlocked("The planning transport is confined to actual Core acceptance.") }
        session = request; state = .ready(sessionID: request.sessionID)
    }
    func resume(_ request: AgentRuntimeSessionRequest) throws { try start(request) }
    func send(_ request: AgentRuntimeTurnRequest) throws -> AsyncStream<AgentRuntimeEventEnvelope> {
        guard let session, session.sessionID == request.sessionID else { throw GateBlocked("The native planning session changed.") }
        guard let next else {
            let reply = ProductionV2PlanningAcceptance.recordingReply(request, phase: try currentPhase(session))
            state = .ready(sessionID: request.sessionID)
            return AsyncStream { continuation in
                continuation.yield(.init(sessionID: request.sessionID, turnID: request.turnID,
                    event: .text(messageID: nil, value: reply, isDelta: false)))
                continuation.yield(.init(sessionID: request.sessionID, turnID: request.turnID, event: .terminal(.completed(.endTurn))))
                continuation.finish()
            }
        }
        let carriesText = request.currentMessage.content.contains { if case .text(let text) = $0 { text.contains(next.text) } else { false } }
        let namesTool = session.hostContext.phaseInstructions?.contains(next.tool) == true
        guard carriesText, ["write_treatment", "write_shotlist"].contains(next.tool), namesTool else {
            let received = request.currentMessage.content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
            failure = "Armed response refused: direction in the message \(carriesText), \(next.tool) in the phase instructions \(namesTool), received: \(received)"
            throw GateBlocked("The planning response did not originate from the current native scoped revision command.")
        }
        self.next = nil; state = .running(sessionID: request.sessionID, turnID: request.turnID)
        return AsyncStream { continuation in
            task = Task { @MainActor in
                let id = "native-repair-" + UUID().uuidString
                func emit(_ event: AgentRuntimeEvent) { continuation.yield(.init(sessionID: request.sessionID, turnID: request.turnID, event: event)) }
                emit(.toolCall(messageID: nil, id: id, name: next.tool, inputJSON: next.json))
                let result = await session.executeTool(id, next.tool, next.json)
                emit(.toolResult(id: id, content: result.content, isError: result.isError))
                if result.isError {
                    failure = result.content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
                } else { completedCalls += 1 }
                emit(.terminal(result.isError ? .failed : .completed(.endTurn)))
                state = .ready(sessionID: request.sessionID); continuation.finish()
            }
        }
    }
    private func currentPhase(_ session: AgentRuntimeSessionRequest) throws -> String {
        guard let home = session.workingDirectory, let root = DataRootResolver.dataRoot(of: home),
              let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: root, expectedPack: nil, expectedProductionContract: .current) else {
            throw GateBlocked("The planning turn has no Core production.")
        }
        let project = try JSONDecoder().decode(ProjectStateData.self,
            from: NativeCockpitReader.stateJSON(dataRoot: root, workflow: workflow))
        guard let phase = project.isComplete ? "complete" : project.nextPhaseName else {
            throw GateBlocked("The planning turn has no current production phase.")
        }
        return phase
    }
    func cancel(sessionID: UUID) { task?.cancel(); task = nil; state = .ready(sessionID: sessionID) }
    func end(sessionID: UUID) { task?.cancel(); task = nil; session = nil; state = .ended(sessionID: sessionID) }
}
