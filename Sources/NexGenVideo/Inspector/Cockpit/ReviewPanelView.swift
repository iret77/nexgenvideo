import SwiftUI
import NexGenEngine

struct ReviewPanelView: View {
    var offersProductionSetup = true
    @Environment(EditorViewModel.self) private var editor

    private enum RenderSurface: Hashable { case takes, film }
    @State private var renderSurface = RenderSurface.takes
    private var renderApproved: Bool { editor.usesProductionPlanningV2 && editor.projectState?.phases.first(where: { $0.phase == "render" })?.approved == true }

    var body: some View {
        layout
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onChange(of: renderApproved, initial: true) { _, approved in renderSurface = approved ? .film : .takes }
    }

    @ViewBuilder
    private var layout: some View {
        if editor.workspaceFocus == .production, editor.productionSelectedPhase == "render" {
            VStack(spacing: AppTheme.Spacing.none) {
                if renderApproved {
                    Picker("Render review", selection: $renderSurface) {
                        Text("Takes").tag(RenderSurface.takes)
                        Text("Film review").tag(RenderSurface.film)
                    }
                    .pickerStyle(.segmented).padding(AppTheme.Spacing.md)
                    .reviewAcceptanceProbe("production.render.review-surface", text: renderSurface == .film ? "film" : "takes")
                }
                if renderApproved, renderSurface == .film {
                    ScrollView { ProductionSequenceReviewView().padding(AppTheme.Spacing.md) }
                } else { TakeWorkspaceView() }
            }
        } else if editor.workspaceFocus == .production, editor.productionSelectedPhase == "sanity" {
            SanityPanelView()
        } else if editor.workspaceFocus == .production, editor.productionSelectedPhase == "frames" {
            SteadyWidthScrollView {
                VStack(spacing: AppTheme.Spacing.none) {
                    if editor.usesProductionPlanningV2 { ProductionFrameCandidatesView() } else { content }
                    FrameFindingsReviewView()
                    ProductionStyleReviewView()
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } else if !editor.hasProductionPipeline {
            // No pipeline yet: the whole pane is one "Start production" call to action. Stacking the
            // Sanity strip below would render a second, identical "No production pipeline" block —
            // Sanity has nothing to gate before a shotlist exists — a doubled, half-clipped message.
            content
        } else {
            SteadyWidthScrollView {
                VStack(spacing: AppTheme.Spacing.none) {
                    ProductionStyleReviewView()
                    FrameFindingsReviewView()
                    TakeReviewView()
                    ProductionSequenceReviewView().padding(AppTheme.Spacing.md)
                    if editor.usesProductionPlanningV2 { ProductionFrameCandidatesView() } else { content }
                    AppDivider()
                    SanityPanelView()
                        .frame(height: AppTheme.ComponentSize.reviewSanityStripHeight)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if editor.hasProductionPipeline {
            CockpitStateView.empty(icon: "photo.on.rectangle.angled", title: "Nothing to review",
                                   message: "The frames phase hasn't produced candidates yet.")
        } else if !offersProductionSetup {
            WorkspaceStateView(
                title: "Review the film",
                message: "Use the preview and timeline to check the cut. Production reviews appear here when available.",
                systemImage: "film"
            ) {}
        } else {
            CockpitStateView.error(editor.workingRoot == nil ? .noProject : .notInitialized, title: "Couldn't load frames",
                                   subject: "the frames",
                                   activePack: InstalledPack.named(editor.activePluginName),
                                   startProduction: { editor.startProduction() },
                                   isStarting: editor.productionStarting, hasProduction: false) {}
        }
    }
}
