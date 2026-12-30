import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

/// The data steps of the owner flows in their native order, without a window, network or provider.
/// A refused tool call fails the test with the step, the tool and the writer's refusal.
@MainActor
@Suite("OwnerFlowDataTests", .serialized)
struct OwnerFlowDataTests {
    typealias Context = ProductionPlanningAcceptanceFixture.Context

    @Test func musicvideo() async throws { try await chain(.musicvideo) }
    @Test func core() async throws { try await chain(.core) }
    @Test func mixed() async throws { try await chain(.mixed) }
    @Test func performance() async throws { try await chain(.performance) }

    static func steps(_ variant: OwnerFlowData.Variant) -> [OwnerFlowData.Step] { OwnerFlowData.Step.allCases }

    private func chain(_ variant: OwnerFlowData.Variant) async throws {
        let route = try OwnerFlowData.Route()
        let (opened, startedAt) = try await startup(variant, route: route)
        let context = Context(document: opened.document, packageURL: opened.packageURL, dataRoot: opened.dataRoot,
            executor: route.executor(editor: opened.editor), presentation: .editorSession)
        var documentOpen = true
        defer { if documentOpen { context.document.close() } }
        #expect(context.document.windowControllers.isEmpty)
        #expect(try ProductionKnowledgePinStoreV1.revision(dataRoot: context.dataRoot) == .current)
        let video = try await ProductionPlanningAcceptanceFixture.makeSourceVideo()
        defer { try? FileManager.default.removeItem(at: video) }
        // The Render Review resolves the planned route through the batch coordinator's provider and catalog.
        let simulator = OwnerFlowData.Simulator(route: route)
        defer { simulator.close() }
        simulator.configure(editor: context.editor)
        var state = OwnerFlowData.State(variant: variant, route: route, sourceVideo: video, simulator: simulator)
        try await ProductionPlanningAcceptanceFixture.approve("script", in: context)
        Self.recordDuration(variant, "startup", since: startedAt)
        for step in Self.steps(variant) {
            let begin = ContinuousClock.now
            do { try await OwnerFlowData.advance(step, state: &state, context: context) } catch {
                Issue.record("\(variant.rawValue) flow, step \(step.rawValue): \(error)")
                throw error
            }
            Self.recordDuration(variant, step.rawValue, since: begin)
        }
        #expect(context.editor.projectState?.isComplete == true)
        #expect(context.editor.projectState?.phases.allSatisfy(\.approved) == true)
        #expect(context.document.windowControllers.isEmpty)
        // Saving a Music Video document needs its resident pack, which only the app process loads; its native section reopens it.
        guard !variant.isMusicvideo else { return }
        let before = try OwnerFlowData.canonicalEvidence(dataRoot: context.dataRoot)
        let begin = ContinuousClock.now
        documentOpen = false
        let reopened = try await OwnerFlowData.saveAndReopen(context, agentService: offlineService, configure: { simulator.configure(editor: $0) },
            executor: { route.executor(editor: $0) })
        defer { reopened.document.close() }
        Self.recordDuration(variant, "reopen", since: begin)
        #expect(try OwnerFlowData.canonicalEvidence(dataRoot: reopened.dataRoot) == before)
        #expect(reopened.editor.projectState?.isComplete == true)
        #expect(reopened.document.windowControllers.isEmpty)
    }

    /// One line per step, so the native sections can be planned from measured preparation times.
    static func recordDuration(_ variant: OwnerFlowData.Variant, _ step: String, since begin: ContinuousClock.Instant) {
        let elapsed = ContinuousClock.now - begin
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        print("[owner-flow-step] {\"variant\": \"\(variant.rawValue)\", \"step\": \"\(step)\", \"seconds\": \(String(format: "%.3f", seconds))}")
    }

    private func startup(_ variant: OwnerFlowData.Variant, route: OwnerFlowData.Route) async throws -> (context: Context, startedAt: ContinuousClock.Instant) {
        let begin = ContinuousClock.now
        guard variant.isMusicvideo else {
            return (try await ProductionPlanningAcceptanceFixture.makeScript(agentService: offlineService, presentation: .editorSession,
                directorStyle: ProductionPlanningAcceptanceFixture.ownerDirectorStyle, finalResolution: .res720p), begin)
        }
        return (try await CurrentMusicvideoFixture.makeScript(finalResolution: .res720p,
            makeExecutor: { route.executor(editor: $0) }, presentation: .editorSession,
            directorStyle: ProductionPlanningAcceptanceFixture.ownerDirectorStyle, agentService: offlineService), begin)
    }

    /// The default service asks the selected AI for its status, which can reach the network.
    private var offlineService: AgentService { AgentService(refreshBackendStatusOnInit: false) }
}
