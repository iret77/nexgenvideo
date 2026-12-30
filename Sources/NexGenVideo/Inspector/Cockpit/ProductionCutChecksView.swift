import NexGenEngine
import SwiftUI

/// The cuts of the review film with what was measured at each one, and the reviewer's decision.
struct ProductionCutChecksView: View {
    let shotIDs: [String]
    let scope: ProductionCutScope
    @Binding var cuts: [ProductionCutChecksV1.Cut]
    @Binding var mirrors: [ProductionCutChecksV1.Mirror]
    let canOpenTimeline: Bool
    let inspect: (ProductionPictureCut) -> Void
    let openTimeline: (ProductionPictureCut) -> Void

    private var plan: SceneContinuityPlanV1? { scope.plan }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            ForEach(scope.lostResults, id: \.shotID) { lost in
                noticeLine(lost.message, needsAttention: true)
                    .reviewAcceptanceProbe("sequence.lost-result." + lost.shotID, text: lost.message)
            }
            Text("Cuts").fontWeight(AppTheme.FontWeight.semibold)
            Text(cuts.isEmpty ? "This film has no picture cuts." : "Watch the film at normal speed, then decide every cut. The film is complete when every cut is clear.")
                .foregroundStyle(AppTheme.Text.secondaryColor)
            if !unremarkable.isEmpty {
                Button("Clear all cuts without a notice (\(unremarkable.count))", action: clearUnremarkable)
                    .buttonStyle(InlineActionButtonStyle())
                    .reviewAcceptanceProbe("sequence.cuts.clear")
            }
            ForEach($cuts) { $row in cutRow($row) }
            ForEach($mirrors) { $row in mirrorRow($row) }
        }
    }

    private var unremarkable: [ProductionCutChecksV1.Cut] { cuts.filter(\.isUnremarkable) }

    private func clearUnremarkable() {
        for index in cuts.indices where cuts[index].isUnremarkable { cuts[index].verdict = .clear }
    }

    /// Only a problem in the picture carries the red glyph; the words stay neutral.
    private func noticeLine(_ text: String, needsAttention: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
            if needsAttention {
                RenderReviewGlyph(weight: .blocking, description: String(localized: "Problem in the picture"))
            }
            Text(text).foregroundStyle(needsAttention ? AppTheme.Text.primaryColor : AppTheme.Text.secondaryColor)
        }
    }

    private func cutRow(_ row: Binding<ProductionCutChecksV1.Cut>) -> some View {
        let value = row.wrappedValue, cut = value.cut, key = String(cut.cutFrame)
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
                Text(verbatim: title(cut))
                    .fontWeight(AppTheme.FontWeight.medium)
                Spacer(minLength: AppTheme.Spacing.sm)
                Text(verbatim: ProductionSequenceReviewView.boundaryTitle(cut.cutFrame)).foregroundStyle(AppTheme.Text.secondaryColor)
            }
            ForEach(Self.notices(value, plan: plan)) { notice in
                noticeLine(notice.text, needsAttention: notice.needsAttention)
            }
            HStack(spacing: AppTheme.Spacing.sm) {
                Button("Inspect cut") { inspect(cut) }.buttonStyle(InlineActionButtonStyle())
                    .reviewAcceptanceProbe("sequence.cut.inspect." + key)
                Button("Open in timeline", systemImage: "arrow.right") { openTimeline(cut) }.buttonStyle(InlineActionButtonStyle()).disabled(!canOpenTimeline)
                    .reviewAcceptanceProbe("sequence.cut.open." + key, state: canOpenTimeline)
            }
            LabeledContent("Decision") {
                Picker("Decision", selection: row.verdict) {
                    Text("Open").tag(ProductionCutChecksV1.Verdict.open)
                    if value.canBeCleared(plan: plan) { Text("Clear").tag(ProductionCutChecksV1.Verdict.clear) }
                    Text("Rejected").tag(ProductionCutChecksV1.Verdict.reject)
                }
                .labelsHidden()
                .reviewAcceptanceProbe("sequence.cut.verdict." + key, text: value.verdict.rawValue)
            }
            if value.measurement?.isLightJump == true, !cut.changesLight(plan: plan) {
                Toggle("This light change is intended", isOn: row.lightChangeIntended)
                    .reviewAcceptanceProbe("sequence.cut.light." + key, state: value.lightChangeIntended)
            }
            LabeledTextField(title: String(localized: "Observation"),
                prompt: String(localized: "What is wrong, or why a light change is intended"),
                text: row.observation, probe: "sequence.cut.observation." + key)
        }
    }

    private func mirrorRow(_ row: Binding<ProductionCutChecksV1.Mirror>) -> some View {
        let value = row.wrappedValue
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text("\(shotName(value.clip.shotID)) is mirrored").fontWeight(AppTheme.FontWeight.medium)
            noticeLine(String(localized: "Turn the mirroring off in the timeline unless every point holds for this shot and its neighbours."),
                needsAttention: !value.isAnswered)
            ForEach(ProductionCutChecksV1.MirrorPoint.allCases, id: \.self) { point in
                Toggle(Self.label(point), isOn: harmless(point, in: row))
                    .reviewAcceptanceProbe("sequence.mirror." + point.rawValue + "." + value.id, state: value.harmless.contains(point))
            }
            LabeledTextField(title: String(localized: "Observation"),
                prompt: String(localized: "Describe why mirroring changes nothing the viewer can notice"),
                text: row.observation, probe: "sequence.mirror.observation." + value.id)
        }
    }

    private func harmless(_ point: ProductionCutChecksV1.MirrorPoint, in row: Binding<ProductionCutChecksV1.Mirror>) -> Binding<Bool> {
        Binding(get: { row.wrappedValue.harmless.contains(point) }, set: { confirmed in
            let current = row.wrappedValue.harmless
            row.wrappedValue.harmless = ProductionCutChecksV1.MirrorPoint.allCases.filter { $0 == point ? confirmed : current.contains($0) }
        })
    }

    private func title(_ cut: ProductionPictureCut) -> String {
        cut.isInsideShot ? String(localized: "Jump inside \(shotName(cut.incomingShotID))")
            : shotName(cut.outgoingShotID) + " → " + shotName(cut.incomingShotID)
    }

    private func shotName(_ id: String?) -> String {
        guard let id, let index = shotIDs.firstIndex(of: id) else { return String(localized: "Added footage") }
        return String(localized: "Shot \(index + 1)")
    }

    struct Notice: Identifiable, Equatable {
        let text: String
        let needsAttention: Bool
        var id: String { text }
    }

    /// The measured flags of a cut in plain words, with what the approved plan says about them.
    static func notices(_ row: ProductionCutChecksV1.Cut, plan: SceneContinuityPlanV1?) -> [Notice] {
        guard let measurement = row.measurement else {
            return [.init(text: String(localized: "This cut could not be measured. Rebuild the review film."), needsAttention: true)]
        }
        var notices: [Notice] = []
        if measurement.isNearDuplicate {
            if let words = row.cut.directedException(plan: plan) {
                notices.append(.init(text: String(localized: "Pictures almost identical. You allowed this jump cut with the Shot List: \(words)"), needsAttention: false))
            } else if row.cut.mayRepeatThePicture(plan: plan) {
                notices.append(.init(text: String(localized: "Pictures almost identical, as planned for a continued shot."), needsAttention: false))
            } else if row.cut.isInsideShot {
                notices.append(.init(text: String(localized: "Pictures almost identical inside one shot. Join the clips again, or change the picture clearly."), needsAttention: true))
            } else {
                notices.append(.init(text: String(localized: "Pictures almost identical. Trim the cut or use another take. Only a jump cut you approve in the Shot List allows it."), needsAttention: true))
            }
        }
        if measurement.isLightJump {
            notices.append(row.cut.changesLight(plan: plan)
                ? .init(text: String(localized: "Light jumps, as planned for a change of time or place."), needsAttention: false)
                : row.lightChangeIntended
                ? .init(text: String(localized: "Light jumps. You confirmed that it is intended."), needsAttention: false)
                : .init(text: String(localized: "Light jumps. Confirm that it is intended, or repair one of the shots."), needsAttention: true))
        }
        return notices
    }

    static func label(_ point: ProductionCutChecksV1.MirrorPoint) -> String {
        switch point {
        case .faces: String(localized: "No face has to match another shot")
        case .text: String(localized: "No readable text, sign or logo")
        case .handedness: String(localized: "No visible handedness and no detail or clothing with a side")
        case .geography: String(localized: "No place, room layout or eyeline fixed by the neighbouring shots")
        case .lightSide: String(localized: "Light and shadows still come from the neighbours' side")
        case .screenDirection: String(localized: "Movement still runs in the neighbours' direction")
        }
    }
}
