import Foundation
import Testing
@testable import NexGenVideo

@Suite("Production start state")
struct ProductionWorkStateTests {
    @Test("Without a workflow the center starts production; settings and existing workflows keep their surface")
    func centerContent() {
        #expect(ProductionCenterContent.resolve(hasPipeline: false, tab: .pipeline, showsPackSurface: false) == .startProduction)
        #expect(ProductionCenterContent.resolve(hasPipeline: false, tab: .story, showsPackSurface: false) == .startProduction)
        #expect(ProductionCenterContent.resolve(hasPipeline: false, tab: .project, showsPackSurface: false) == .phaseSurface)
        #expect(ProductionCenterContent.resolve(hasPipeline: false, tab: .pipeline, showsPackSurface: true) == .phaseSurface)
        #expect(ProductionCenterContent.resolve(hasPipeline: true, tab: .pipeline, showsPackSurface: false) == .phaseSurface)
    }

    @Test("The phase dock appears only for a workflow or an open host decision")
    func dockPresence() {
        #expect(!ProductionCenterContent.showsDock(hasPipeline: false, hostDecisionPending: false))
        #expect(ProductionCenterContent.showsDock(hasPipeline: false, hostDecisionPending: true))
        #expect(ProductionCenterContent.showsDock(hasPipeline: true, hostDecisionPending: false))
    }

    @Test("Start production is enabled only when nothing else owns the project, and starting disables it")
    func startState() {
        let idle = ProductionStartState.resolve(starting: false, packUnavailable: false,
            hostDecisionPending: false, workRunning: false)
        #expect(idle == .available)
        #expect(idle.isEnabled)
        #expect(idle.reason == nil)
        #expect(idle.title == "Production not started")
        #expect(idle.message(workflowName: "Music Video").contains("the Music Video workflow"))
        #expect(idle.message(workflowName: nil).contains("this project's workflow"))

        let starting = ProductionStartState.resolve(starting: true, packUnavailable: false,
            hostDecisionPending: true, workRunning: true)
        #expect(starting == .starting)
        #expect(!starting.isEnabled)
        #expect(starting.title == "Setting up production…")
        #expect(starting.message(workflowName: "Music Video") == "The workflow appears here when setup is complete.")

        for state in [
            ProductionStartState.resolve(starting: false, packUnavailable: true, hostDecisionPending: false, workRunning: false),
            ProductionStartState.resolve(starting: false, packUnavailable: false, hostDecisionPending: true, workRunning: false),
            ProductionStartState.resolve(starting: false, packUnavailable: false, hostDecisionPending: false, workRunning: true),
        ] {
            #expect(!state.isEnabled)
            #expect(state.reason?.isEmpty == false)
        }
    }
}
