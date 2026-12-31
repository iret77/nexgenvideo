import SwiftUI

@MainActor
final class GenerationBatchReviewRuntimeEvidence {
    struct DetailsActionReceipt {
        let sequence: Int
        let itemID: String
        let expandedItemIDsBefore: Set<String>
        let expandedItemIDsAfter: Set<String>
    }

    private(set) var detailsActionReceipts: [DetailsActionReceipt] = []

    func recordDetailsAction(
        itemID: String,
        expandedItemIDsBefore: Set<String>,
        expandedItemIDsAfter: Set<String>
    ) {
        detailsActionReceipts.append(DetailsActionReceipt(
            sequence: detailsActionReceipts.count + 1,
            itemID: itemID,
            expandedItemIDsBefore: expandedItemIDsBefore,
            expandedItemIDsAfter: expandedItemIDsAfter
        ))
    }

    private(set) var focusedRemoveItemID: String?
    private(set) var focusedDetailsItemID: String?

    func recordRemoveFocus(_ itemID: String?) {
        focusedRemoveItemID = itemID
    }

    func recordDetailsFocus(_ itemID: String?) {
        focusedDetailsItemID = itemID
    }
}

struct GenerationBatchReviewControls: Equatable {
    let canEdit: Bool
    let canRetryPricing: Bool
    let canApprove: Bool
    let canApproveWithoutEstimate: Bool

    init(
        hasVerifiedTotal: Bool,
        hasRetryablePricingFailure: Bool,
        isCommitting: Bool,
        isRecovering: Bool,
        referencesReady: Bool = true
    ) {
        canEdit = !isCommitting
        canRetryPricing = hasRetryablePricingFailure && !isCommitting && !isRecovering
        canApprove = hasVerifiedTotal && !isCommitting && !isRecovering && referencesReady
        canApproveWithoutEstimate = !hasVerifiedTotal && !isCommitting && !isRecovering && referencesReady
    }
}

struct GenerationBatchCard: View {
    @Environment(\.productionDecisionCompact) private var compact
    let editor: EditorViewModel
    var runtimeEvidenceEnabled = false
    var runtimeEvidence: GenerationBatchReviewRuntimeEvidence? = nil

    @State private var expandedItemIDs: Set<String> = []
    @FocusState private var focusedRemoveItemID: String?
    @FocusState private var focusedDetailsItemID: String?

    var body: some View {
        let coordinator = editor.generationBatchCoordinator
        if let batch = coordinator.pending {
            let projection = GenerationBatchReviewProjection(
                batch: batch,
                destinationName: { GenerationDestinationPresentation.label($0, editor: editor) }
            )
            let controls = GenerationBatchReviewControls(
                hasVerifiedTotal: batch.totalEUR != nil,
                hasRetryablePricingFailure: coordinator.canRetryPricing,
                isCommitting: coordinator.approving,
                isRecovering: coordinator.isRecovering,
                referencesReady: coordinator.canApprovePending
            )
            GenerationApprovalCard(
                title: [GenerationApprovalPresentation.actionLabel(packages: batch.payload.items.map(\.package)),
                    batch.payload.phase.map(PhaseDisplay.label)].compactMap { $0 }.joined(separator: " · "),
                subtitle: compact ? Self.compactSubtitle(projection, totalEUR: batch.totalEUR) : nil,
                reviewLabel: "Show all \(projection.itemCount) requests",
                fillsMaximumHeight: !compact && projection.itemCount > 1,
                identifier: "generation-batch",
                runtimeEvidenceEnabled: runtimeEvidenceEnabled
            ) { compact in
                body(batch: batch, projection: projection, controls: controls, compact: compact)
            } footer: { compact in
                footer(batch: batch, projection: projection, controls: controls, compact: compact)
            }
            .accessibilityIdentifier("generationBatch.review")
            .task(id: coordinator.preflightKey(editor: editor)) {
                await coordinator.preflight(editor: editor, expectedBatchID: batch.id)
            }
            .onChange(of: Set(batch.payload.items.map(\.id))) { _, currentIDs in
                expandedItemIDs.formIntersection(currentIDs)
                if runtimeEvidenceEnabled,
                   focusedRemoveItemID.map({ !currentIDs.contains($0) }) ?? true {
                    focusedRemoveItemID = batch.payload.items.first?.id
                }
            }
            .onAppear {
                if runtimeEvidenceEnabled { focusedRemoveItemID = batch.payload.items.first?.id }
            }
            .onChange(of: focusedRemoveItemID, initial: true) { _, itemID in
                if runtimeEvidenceEnabled { runtimeEvidence?.recordRemoveFocus(itemID) }
            }
            .onChange(of: focusedDetailsItemID, initial: true) { _, itemID in
                if runtimeEvidenceEnabled { runtimeEvidence?.recordDetailsFocus(itemID) }
            }
        }
    }

    /// A long description must not push the row out of the dock; its details show all of it.
    static func purposeLines(isExpanded: Bool) -> Int? { isExpanded ? nil : 2 }

    /// The compact card drops its request rows, so model, provider and cost stay in its one subtitle line.
    static func compactSubtitle(_ projection: GenerationBatchReviewProjection, totalEUR: Double?) -> String {
        let cost = totalEUR.map { "Estimated total: " + GenerationPackageReviewView.euro($0) } ?? "Cost unknown · Provider charges apply"
        return [routeSummary(projection), cost].compactMap { $0 }.joined(separator: " · ")
    }

    /// One line for all requests without a price; the compact card's subtitle already says when none has one.
    static func unknownCostLine(_ projection: GenerationBatchReviewProjection, compact: Bool) -> String? {
        let unknown = projection.unknownPriceCount
        guard unknown > 0, !(compact && unknown == projection.itemCount) else { return nil }
        let count = unknown == projection.itemCount ? String(localized: "Cost unknown.")
            : String(localized: "Cost unknown for \(unknown) of \(projection.itemCount) requests.")
        return count + " " + String(localized: "Provider charges apply. The cost is recorded only if the provider reports it.")
    }

    private static func routeSummary(_ projection: GenerationBatchReviewProjection) -> String? {
        projection.routes.first.map { route -> String in
            let differing = projection.itemCount - route.count
            guard differing > 0 else { return route.label }
            return "\(route.count) × \(route.label) · " + (differing == 1
                ? String(localized: "1 route differs")
                : String(localized: "\(differing) routes differ"))
        }
    }

    private func requestSummary(_ projection: GenerationBatchReviewProjection) -> String? {
        let output = projection.commonOutputCount.map {
            $0 == 1 ? String(localized: "1 output each") : String(localized: "\($0) outputs each")
        }
        let route = Self.routeSummary(projection)
        let destination = projection.commonDestinationLabel.map { String(localized: "Results: \($0)") }
        let values = [route, output, destination].compactMap { $0 }
        return values.isEmpty ? nil : values.joined(separator: " · ")
    }

    @ViewBuilder
    private func body(
        batch: GenerationBatch,
        projection: GenerationBatchReviewProjection,
        controls: GenerationBatchReviewControls,
        compact: Bool
    ) -> some View {
        if compact {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                decisionMessages
                // As many requests as fit; the button of the card shows all of them.
                GenerationBatchFittingRows(count: projection.itemCount) { limit in
                    requestRows(batch: batch, projection: projection, controls: controls, limit: limit)
                }
            }.clipped()
        } else {
            ScrollView { requestRows(batch: batch, projection: projection, controls: controls) }
                .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func requestRows(batch: GenerationBatch, projection: GenerationBatchReviewProjection,
                             controls: GenerationBatchReviewControls, limit: Int? = nil) -> some View {
            LazyVStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                if let summary = requestSummary(projection) {
                    Text(summary)
                        .interfaceFont(size: AppTheme.FontSize.xxs)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let cost = Self.unknownCostLine(projection, compact: limit != nil) {
                    Text(cost)
                        .interfaceFont(size: AppTheme.FontSize.xxs)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(projection.leading(limit ?? projection.itemCount), id: \.section.id) { section, items in
                    Section {
                        ForEach(items) { item in
                            if let source = batch.payload.items.first(where: { $0.id == item.id }) {
                                GenerationBatchItemRow(
                                    item: item,
                                    package: source.package,
                                    showsRoute: item.routeID != projection.dominantRouteID,
                                    showsOutputCount: projection.commonOutputCount == nil,
                                    showsDestination: projection.commonDestinationLabel == nil,
                                    isExpanded: expandedItemIDs.contains(item.id),
                                    isRecovering: editor.generationBatchCoordinator.recoveringItemIDs.contains(item.id),
                                    routeOptions: editor.generationBatchCoordinator.routeOptions(itemID: item.id, editor: editor),
                                    canEdit: controls.canEdit,
                                    inlinesReferences: limit != nil,
                                    runtimeEvidenceEnabled: runtimeEvidenceEnabled,
                                    focusedRemoveItemID: $focusedRemoveItemID,
                                    focusedDetailsItemID: $focusedDetailsItemID,
                                    onToggleDetails: { toggleDetails(item.id) },
                                    onRemove: {
                                        expandedItemIDs.remove(item.id)
                                        editor.generationBatchCoordinator.remove(itemID: item.id, editor: editor)
                                    },
                                    onChangeRoute: { option in
                                        Task {
                                            await editor.generationBatchCoordinator.changeRoute(
                                                itemID: item.id,
                                                option: option,
                                                editor: editor
                                            )
                                        }
                                    }
                                )
                            }
                        }
                    } header: {
                        // Not pinned: a pinned header occludes the only visible row in a short viewport.
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Text(section.group.title.uppercased())
                                .interfaceFont(size: AppTheme.FontSize.xxs, weight: AppTheme.FontWeight.semibold)
                                .tracking(AppTheme.Tracking.subtle)
                                .foregroundStyle(AppTheme.Text.mutedColor)
                            Spacer(minLength: AppTheme.Spacing.sm)
                            Text("\(section.items.count)")
                                .interfaceFont(size: AppTheme.FontSize.xxs, weight: AppTheme.FontWeight.medium)
                                .foregroundStyle(AppTheme.Text.mutedColor)
                        }
                        .padding(.vertical, AppTheme.Spacing.xs)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(GenerationBatchRuntimeProbe(identifier: "generation-batch.list", enabled: runtimeEvidenceEnabled))
    }

    private func footer(
        batch: GenerationBatch,
        projection: GenerationBatchReviewProjection,
        controls: GenerationBatchReviewControls,
        compact: Bool
    ) -> some View {
        let coordinator = editor.generationBatchCoordinator
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            AppDivider()
            if !compact {
                priceSummary(batch: batch, projection: projection)
                    .modifier(GenerationBatchRuntimeProbe(identifier: "generation-batch.cost", enabled: runtimeEvidenceEnabled))
            }
            if !compact { decisionMessages }
            GenerationApprovalActions(
                actionLabel: GenerationApprovalPresentation.actionLabel(packages: batch.payload.items.map(\.package)),
                phase: batch.payload.phase,
                canApprove: controls.canApprove || controls.canApproveWithoutEstimate,
                canEdit: controls.canEdit,
                onApprove: {
                    editor.revealPendingGenerationResult()
                    Task {
                        await coordinator.approve(editor: editor, expectedBatchID: batch.id,
                            approval: batch.totalEUR == nil ? .acceptUnknownPrices : .verifiedPrices)
                    }
                },
                onDecline: { coordinator.decline(editor: editor) },
                onApprovePhase: {
                    editor.revealPendingGenerationResult()
                    Task { await coordinator.approveForPhase(editor: editor, expectedBatchID: batch.id) }
                },
                onRevise: { coordinator.requestRevision(editor: editor) },
                onRetryPricing: coordinator.canRetryPricing
                    ? { Task { await coordinator.retryPricing(editor: editor) } } : nil,
                canRetryPricing: controls.canRetryPricing,
                identifier: "generation-batch",
                runtimeEvidenceEnabled: runtimeEvidenceEnabled,
                revisionRequired: coordinator.preflightIssue != nil,
                hasUnknownPrice: batch.totalEUR == nil
            )
        }
    }

    private var decisionMessages: some View {
        let coordinator = editor.generationBatchCoordinator
        return Group {
            if let reason = busyReason {
                Text(reason)
                    .interfaceFont(size: AppTheme.FontSize.xxs)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(GenerationBatchRuntimeProbe(
                        identifier: "generation-batch.busy-reason",
                        enabled: runtimeEvidenceEnabled
                    ))
            }
            if let issue = coordinator.preflightIssue {
                Text("Generation cannot start. Ask the agent to revise this request.")
                    .interfaceFont(size: AppTheme.FontSize.xxs, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Status.errorColor)
                    .fixedSize(horizontal: false, vertical: true)
                Text(issue)
                    .interfaceFont(size: AppTheme.FontSize.xxs)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(GenerationBatchRuntimeProbe(
                        identifier: "generation-batch.preflight-issue",
                        enabled: runtimeEvidenceEnabled,
                        acceptanceText: issue
                    ))
            } else if let error = coordinator.error {
                Text(error.hasPrefix("Generation approval failed:")
                    ? String(localized: "Generation approval failed.")
                    : String(localized: "The generation request could not be changed."))
                    .interfaceFont(size: AppTheme.FontSize.xxs)
                    .foregroundStyle(AppTheme.Status.errorColor)
                DisclosureSection("Error details") {
                    Text(error).interfaceFont(size: AppTheme.FontSize.xxs).textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder
    private func priceSummary(
        batch: GenerationBatch,
        projection: GenerationBatchReviewProjection
    ) -> some View {
        if let total = batch.totalEUR {
            HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
                Text("Estimated total")
                    .interfaceFont(size: AppTheme.FontSize.xs, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                Spacer(minLength: AppTheme.Spacing.sm)
                Text(GenerationPackageReviewView.euro(total))
                    .interfaceFont(size: AppTheme.FontSize.xs, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.primaryColor)
            }
        } else {
            Text(unknownPriceLabel(batch: batch, projection: projection))
                .interfaceFont(size: AppTheme.FontSize.xs, weight: AppTheme.FontWeight.semibold)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func unknownPriceLabel(
        batch: GenerationBatch,
        projection: GenerationBatchReviewProjection
    ) -> String {
        let unknown = projection.unknownPriceCount
        guard unknown < projection.itemCount else {
            return unknown == 1
                ? String(localized: "1 request: cost unknown")
                : String(localized: "\(unknown) requests: cost unknown")
        }
        let known = GenerationPackageReviewView.euro(knownEUR(batch))
        return unknown == 1
            ? String(localized: "1 request: cost unknown · Known estimate: \(known)")
            : String(localized: "\(unknown) requests: cost unknown · Known estimate: \(known)")
    }

    private func knownEUR(_ batch: GenerationBatch) -> Double {
        batch.payload.items.compactMap { $0.package.payload.estimate?.eurAmount }.reduce(0, +)
    }

    private var busyReason: String? {
        let coordinator = editor.generationBatchCoordinator
        if coordinator.preflighting { return String(localized: "Checking generation inputs…") }
        if coordinator.approving { return String(localized: "Approving the retained requests…") }
        guard coordinator.isRecovering else { return nil }
        let count = coordinator.recoveringItemIDs.count
        return count == 1
            ? String(localized: "Updating 1 request. Approve resumes when it finishes.")
            : String(localized: "Updating \(count) requests. Approve resumes when they finish.")
    }

    private func toggleDetails(_ itemID: String) {
        let before = expandedItemIDs
        var after = before
        if after.contains(itemID) { after.remove(itemID) }
        else { after.insert(itemID) }
        expandedItemIDs = after
        if runtimeEvidenceEnabled {
            runtimeEvidence?.recordDetailsAction(
                itemID: itemID,
                expandedItemIDsBefore: before,
                expandedItemIDsAfter: after
            )
        }
    }
}

/// The most rows its height holds, or none; it never scrolls inside the dock.
struct GenerationBatchFittingRows<Rows: View>: View {
    let count: Int
    @ViewBuilder let rows: (_ limit: Int) -> Rows

    /// The dock never holds more; every candidate is a complete set of rows, so their number stays bounded.
    static var most: Int { 6 }
    static func candidates(count: Int) -> [Int] { Array((1...max(1, min(count, most))).reversed()) }

    var body: some View {
        ViewThatFits(in: .vertical) {
            ForEach(Self.candidates(count: count), id: \.self) { rows($0) }
            AppTheme.Background.clearColor.frame(height: AppTheme.Spacing.none)
        }
    }
}

private struct GenerationBatchItemRow: View {
    @Environment(\.interfaceScale) private var interfaceScale

    let item: GenerationBatchReviewProjection.Item
    let package: GenerationPackageV1
    let showsRoute: Bool
    let showsOutputCount: Bool
    let showsDestination: Bool
    let isExpanded: Bool
    let isRecovering: Bool
    let routeOptions: [SpendOption]
    let canEdit: Bool
    /// The dock keeps the pictures beside the title while the row is wide enough.
    let inlinesReferences: Bool
    let runtimeEvidenceEnabled: Bool
    let focusedRemoveItemID: FocusState<String?>.Binding
    let focusedDetailsItemID: FocusState<String?>.Binding
    let onToggleDetails: () -> Void
    let onRemove: () -> Void
    let onChangeRoute: (SpendOption) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            AppDivider()
            ViewThatFits(in: .horizontal) {
                if inlinesReferences, item.referenceCount > 0 {
                    HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
                        numberBadge
                        purposeBlock
                            .frame(
                                minWidth: AppTheme.ComponentSize.generationBatchPurposeMinWidth * interfaceScale,
                                idealWidth: AppTheme.ComponentSize.generationBatchPurposeMinWidth * interfaceScale,
                                maxWidth: .infinity,
                                alignment: .leading
                            )
                        references.fixedSize()
                        price
                    }
                }
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
                        numberBadge
                        purposeBlock
                            .frame(
                                minWidth: AppTheme.ComponentSize.generationBatchPurposeMinWidth * interfaceScale,
                                maxWidth: .infinity,
                                alignment: .leading
                            )
                        price
                    }
                    if item.referenceCount > 0 { references }
                }
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
                        numberBadge
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                            purposeBlock
                            price.frame(maxWidth: .infinity, alignment: .trailing)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if item.referenceCount > 0 { references }
                }
            }
            WrapLayout(spacing: AppTheme.Spacing.sm) {
                Button(isExpanded ? "Hide details" : "Details", action: onToggleDetails)
                    .buttonStyle(.capsule(.secondary, size: .small))
                    .focused(focusedDetailsItemID, equals: item.id)
                    .accessibilityIdentifier("generation-batch.details.\(item.id)")
                    .modifier(GenerationBatchRuntimeProbe(
                        identifier: "generation-batch.details.\(item.id)",
                        enabled: runtimeEvidenceEnabled
                    ))
                removeButton
            }
            if isRecovering {
                HStack(spacing: AppTheme.Spacing.xs) {
                    ProgressView().controlSize(.small)
                    Text("Preparing updated request…")
                        .interfaceFont(size: AppTheme.FontSize.xxs)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                }
            }
            if isExpanded {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    if !routeOptions.isEmpty {
                        NativeChoicePicker(
                            label: String(localized: "Change model"),
                            options: [.init(id: "", title: String(localized: "Keep current model"))]
                                + routeOptions.map {
                                    .init(id: $0.id, title: "\($0.modelName) · \($0.providerLabel)", help: $0.target.endpoint)
                                },
                            selection: Binding(get: { "" }, set: { id in
                                guard let option = routeOptions.first(where: { $0.id == id }) else { return }
                                onChangeRoute(option)
                            })
                        )
                        .disabled(!canEdit || isRecovering)
                    }
                    GenerationPackageReviewView(package: package)
                }
                .padding(AppTheme.Spacing.sm)
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                        .fill(AppTheme.Background.surfaceColor)
                )
                .modifier(GenerationBatchRuntimeProbe(
                    identifier: "generation-batch.expanded.\(item.id)",
                    enabled: runtimeEvidenceEnabled
                ))
            }
        }
        .padding(.vertical, AppTheme.Spacing.sm)
        .modifier(GenerationBatchRuntimeProbe(
            identifier: "generation-batch.item.\(item.id)",
            enabled: runtimeEvidenceEnabled
        ))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Request \(item.manifestIndex + 1), \(item.purpose)")
    }

    private var compactReferenceLimit: Int { 3 }

    private var references: some View {
        HStack(alignment: .bottom, spacing: AppTheme.Spacing.xs) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                Text("Input")
                    .interfaceFont(size: AppTheme.FontSize.xxs, weight: AppTheme.FontWeight.medium)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                GenerationReferenceThumbnails(package: package, style: .compact, limit: compactReferenceLimit)
            }
            if item.referenceCount > compactReferenceLimit {
                Text("+\(item.referenceCount - compactReferenceLimit)")
                    .interfaceFont(size: AppTheme.FontSize.xxs, weight: AppTheme.FontWeight.medium)
                    .foregroundStyle(AppTheme.Text.mutedColor)
            }
        }
    }

    private var numberBadge: some View {
        Text("\(item.manifestIndex + 1)")
            .interfaceFont(size: AppTheme.FontSize.xxs, weight: AppTheme.FontWeight.semibold)
            .foregroundStyle(AppTheme.Text.secondaryColor)
            .frame(
                width: AppTheme.IconSize.mdLg * interfaceScale,
                height: AppTheme.IconSize.mdLg * interfaceScale
            )
            .background(Circle().fill(AppTheme.Background.prominentColor))
    }

    private var purposeBlock: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text(item.purpose)
                .interfaceFont(size: AppTheme.FontSize.xs, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .lineLimit(GenerationBatchCard.purposeLines(isExpanded: isExpanded))
                .fixedSize(horizontal: false, vertical: true)
                .help(isExpanded ? "" : item.purpose)
            if !isExpanded, let retake = item.retakeLine {
                Text(retake)
                    .interfaceFont(size: AppTheme.FontSize.xxs)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .lineLimit(GenerationBatchCard.purposeLines(isExpanded: false))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let summary {
                Text(summary)
                    .interfaceFont(size: AppTheme.FontSize.xxs)
                    .foregroundStyle(AppTheme.Text.mutedColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // Requests without a price are named once above the list.
    @ViewBuilder private var price: some View {
        if let euro = item.priceEUR {
            Text(GenerationPackageReviewView.euro(euro))
                .interfaceFont(size: AppTheme.FontSize.xxs, weight: AppTheme.FontWeight.semibold)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var summary: String? {
        let output = item.outputCount == 1
            ? String(localized: "1 output")
            : String(localized: "\(item.outputCount) outputs")
        let values = [
            showsOutputCount ? output : nil,
            showsDestination ? item.destinationLabel : nil,
            showsRoute ? item.routeLabel : nil,
        ].compactMap { $0 }
        return values.isEmpty ? nil : values.joined(separator: " · ")
    }

    private var removeButton: some View {
        Button("Remove", action: onRemove)
            .buttonStyle(.capsule(.secondary, size: .small))
            .disabled(!canEdit)
            .accessibilityLabel("Remove request \(item.manifestIndex + 1), \(item.purpose)")
            .accessibilityIdentifier("generation-batch.remove.\(item.id)")
            .modifier(GenerationBatchRuntimeProbe(
                identifier: "generation-batch.remove.\(item.id)",
                enabled: runtimeEvidenceEnabled
            ))
            .focused(focusedRemoveItemID, equals: item.id)
    }
}

struct GenerationBatchRuntimeProbe: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    let identifier: String
    let enabled: Bool
    var acceptanceText: String? = nil

    @ViewBuilder
    func body(content: Content) -> some View {
        content.background {
            if enabled {
                // The probe's NSView must not answer the accessibility hit test of the control it measures.
                AppRelaunchClickProbe(identifier: identifier, acceptanceState: isEnabled, acceptanceText: acceptanceText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

// Prefers room for one complete request over the usual bound; a shorter offer shrinks only the list.
struct GenerationBatchDecisionLayout: SwiftUI.Layout {
    let maximumHeight: CGFloat
    let minimumBodyHeight: CGFloat
    let spacing: CGFloat
    let fillsMaximumHeight: Bool
    var hasExplicitHeightLimit = false

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: LayoutSubviews,
        cache: inout ()
    ) -> CGSize {
        guard subviews.count == 3 else { return .zero }
        let width = finite(proposal.width) ?? subviews.map {
            finite($0.sizeThatFits(.unspecified).width) ?? AppTheme.Spacing.none
        }.max() ?? AppTheme.Spacing.none
        let childProposal = ProposedViewSize(width: width, height: nil)
        let fixed = (finite(subviews[0].sizeThatFits(childProposal).height) ?? AppTheme.Spacing.none)
            + (finite(subviews[2].sizeThatFits(childProposal).height) ?? AppTheme.Spacing.none)
            + spacing + spacing
        let proposedHeight = finite(proposal.height)
        let preferredMaximum = fillsMaximumHeight && !hasExplicitHeightLimit
            ? max(maximumHeight, proposedHeight ?? maximumHeight) : maximumHeight
        let ceiling = max(preferredMaximum, fixed + (hasExplicitHeightLimit ? AppTheme.Spacing.none : minimumBodyHeight))
        let available = min(max(proposedHeight ?? ceiling, fixed), ceiling)
        let bodyProposal = ProposedViewSize(width: width, height: hasExplicitHeightLimit ? available - fixed : nil)
        let body = finite(subviews[1].sizeThatFits(bodyProposal).height) ?? minimumBodyHeight
        let height = fillsMaximumHeight ? available : min(fixed + body, available)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: LayoutSubviews,
        cache: inout ()
    ) {
        guard subviews.count == 3 else { return }
        let width = finite(bounds.width) ?? AppTheme.Spacing.none
        let fixedProposal = ProposedViewSize(width: width, height: nil)
        let headerHeight = finite(subviews[0].sizeThatFits(fixedProposal).height) ?? AppTheme.Spacing.none
        let footerHeight = finite(subviews[2].sizeThatFits(fixedProposal).height) ?? AppTheme.Spacing.none
        let bodyHeight = max(
            AppTheme.Spacing.none,
            bounds.height - headerHeight - footerHeight - spacing - spacing
        )
        var y = bounds.minY
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: y),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: width, height: headerHeight)
        )
        y += headerHeight + spacing
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: y),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: width, height: bodyHeight)
        )
        y += bodyHeight + spacing
        subviews[2].place(
            at: CGPoint(x: bounds.minX, y: y),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: width, height: footerHeight)
        )
    }

    private func finite(_ value: CGFloat?) -> CGFloat? {
        guard let value, value.isFinite else { return nil }
        return min(max(value, AppTheme.Spacing.none), AppTheme.Layout.safeDimensionCeiling)
    }

    func explicitAlignment(
        of guide: HorizontalAlignment,
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: LayoutSubviews,
        cache: inout ()
    ) -> CGFloat? {
        nil
    }

    func explicitAlignment(
        of guide: VerticalAlignment,
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: LayoutSubviews,
        cache: inout ()
    ) -> CGFloat? {
        nil
    }
}
