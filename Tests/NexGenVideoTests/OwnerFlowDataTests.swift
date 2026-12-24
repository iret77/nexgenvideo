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

    /// The generated take still needs its native batch approval, so those flows end with the approved Render Review.
    static func steps(_ variant: OwnerFlowData.Variant) -> [OwnerFlowData.Step] {
        OwnerFlowData.Step.allCases.filter { $0 != .render || !variant.generatesFirstShot }
    }

    private func chain(_ variant: OwnerFlowData.Variant) async throws {
        let route = try OwnerFlowData.Route()
        let started = try await startup(variant, route: route)
        defer { started.document.close() }
        let context = Context(document: started.document, packageURL: started.packageURL, dataRoot: started.dataRoot,
            executor: route.executor(editor: started.editor), presentation: .editorSession)
        #expect(context.document.windowControllers.isEmpty)
        let video = try await ProductionPlanningAcceptanceFixture.makeSourceVideo()
        defer { try? FileManager.default.removeItem(at: video) }
        var state = OwnerFlowData.State(variant: variant, route: route, sourceVideo: video)
        try await ProductionPlanningAcceptanceFixture.approve("script", in: context)
        for step in Self.steps(variant) {
            do { try await OwnerFlowData.advance(step, state: &state, context: context) } catch {
                Issue.record("\(variant.rawValue) flow, step \(step.rawValue): \(error)")
                throw error
            }
        }
        let last = Self.steps(variant).last?.phase
        #expect(context.editor.projectState?.phases.first(where: { $0.phase == last })?.approved == true)
        #expect(context.editor.projectState?.phases.prefix(while: { $0.phase != last }).allSatisfy(\.approved) == true)
        #expect(context.document.windowControllers.isEmpty)
    }

    private func startup(_ variant: OwnerFlowData.Variant, route: OwnerFlowData.Route) async throws -> Context {
        guard variant.isMusicvideo else { return try await ProductionPlanningAcceptanceFixture.makeScript(presentation: .editorSession) }
        return try await CurrentMusicvideoFixture.makeScript(finalResolution: .res720p,
            makeExecutor: { route.executor(editor: $0) }, presentation: .editorSession)
    }
}
