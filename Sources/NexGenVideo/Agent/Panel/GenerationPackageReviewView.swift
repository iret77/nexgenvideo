import AppKit
import SwiftUI

struct GenerationPackageReviewView: View {
    @Environment(EditorViewModel.self) private var editor

    let package: GenerationPackageV1
    let probePrefix: String?
    /// Stands in for the prompt when the request says what the image must show.
    let expected: String?

    init(package: GenerationPackageV1, probePrefix: String? = nil, expected: String? = nil) {
        self.package = package; self.probePrefix = probePrefix; self.expected = expected
    }

    private func probeID(_ suffix: String) -> String { (probePrefix ?? "generation.package." + package.id) + "." + suffix }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            if let line = expected ?? (package.payload.intent.isEmpty ? nil : package.payload.intent) {
                Text(line)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let retake = package.payload.generationInput.retake {
                Text(retake.approvalLine)
                    .interfaceFont(size: AppTheme.FontSize.xxs)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .reviewAcceptanceProbe(probeID("retake"), text: retake.approvalLine)
            }
            Text(Self.routeLabel(package))
                .interfaceFont(size: AppTheme.FontSize.xs, weight: AppTheme.FontWeight.semibold)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .fixedSize(horizontal: false, vertical: true)
            Text("\(outputLabel) · Results: \(destinationLabel)")
                .interfaceFont(size: AppTheme.FontSize.xxs)
                .foregroundStyle(AppTheme.Text.secondaryColor)
            if package.payload.destination.kind == "replace_clip" {
                Text(package.payload.destination.resetTrim == true
                    ? "Replace this clip and linked sources. Reset their source trims."
                    : "Replace this clip and linked sources. Keep their current trims.")
                    .interfaceFont(size: AppTheme.FontSize.xxs)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
            if let trim = package.payload.generationInput.sourceRange?.trim {
                Text("Source range: \(trim.trimStartFrame) + \(trim.sourceFramesConsumed) frames at \(trim.fps) fps")
                    .interfaceFont(size: AppTheme.FontSize.xxs)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
            pricing
            if !package.payload.references.isEmpty {
                Text("Input references")
                    .interfaceFont(size: AppTheme.FontSize.xxs, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                GenerationReferenceThumbnails(package: package, style: .labeled)
            }
            if let missing = Self.missingReferences(package) {
                Text(missing)
                    .interfaceFont(size: AppTheme.FontSize.xxs)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            DisclosureSection("Request details") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    if let prompt = Self.providerPrompt(package.payload.prompt) {
                        Text("Provider prompt")
                            .interfaceFont(size: AppTheme.FontSize.xxs, weight: AppTheme.FontWeight.semibold)
                            .foregroundStyle(AppTheme.Text.secondaryColor)
                        PromptTextBlock(text: prompt, probe: probeID("prompt"), subject: package.id)
                        Button("Copy provider prompt") { copy(prompt) }
                            .reviewAcceptanceProbe(probeID("copy-prompt"))
                            .buttonStyle(InlineActionButtonStyle())
                    }
                    DisclosureSection("Exact request parameters", probe: probeID("parameters")) {
                        Text(package.payload.requestParametersJSON)
                            .interfaceFont(size: AppTheme.FontSize.xxs)
                            .textSelection(.enabled)
                    }
                    Text(exactRouteLabel)
                        .interfaceFont(size: AppTheme.FontSize.xxs)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .textSelection(.enabled)
                    Text("Compiler inputs: \(package.payload.compilerInputsSHA256)")
                        .interfaceFont(size: AppTheme.FontSize.xxs)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .textSelection(.enabled)
                    ForEach(Array(package.payload.references.enumerated()), id: \.offset) { index, receipt in
                        Text(
                            "Reference \(index + 1): source \(receipt.sourceSHA256) · submitted \(receipt.submittedSHA256)"
                        )
                        .interfaceFont(size: AppTheme.FontSize.xxs)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .textSelection(.enabled)
                    }
                    routeEvidence
                    Text("Render: \(package.renderID)")
                        .interfaceFont(size: AppTheme.FontSize.xxs)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .textSelection(.enabled)
                    Text("Package: \(package.id)")
                        .interfaceFont(size: AppTheme.FontSize.xxs)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .textSelection(.enabled)
                    Button("Copy package details") {
                        if let data = try? GenerationPackageV1.canonicalData(package),
                           let text = String(data: data, encoding: .utf8) {
                            copy(text)
                        }
                    }
                    .buttonStyle(InlineActionButtonStyle())
                    .reviewAcceptanceProbe(probeID("copy-package"))
                }
                .padding(.top, AppTheme.Spacing.xs)
            }
            .reviewAcceptanceProbe(probeID("details"))
        }
    }

    /// The prompt the provider receives, or nil for a request that carries none.
    static func providerPrompt(_ prompt: String) -> String? {
        prompt.contains { !$0.isWhitespace } ? prompt : nil
    }

    static func routeLabel(_ package: GenerationPackageV1) -> String {
        "\(ModelRegistry.displayName(for: package.payload.target.modelId)) · \(package.payload.target.provider.displayName)"
    }

    /// Approved images a Storyboard sketch wanted but this model's request does not carry.
    static func missingReferences(_ package: GenerationPackageV1) -> String? {
        guard package.payload.binding.shotId == "none", let plan = package.payload.generationInput.frameReferencePlan else { return nil }
        let names = StoryboardSketchReferences.missing(plan)
        guard !names.isEmpty else { return nil }
        return String(localized: "Not sent as references: \(names.joined(separator: ", "))")
    }

    private var outputLabel: String {
        switch package.payload.modality {
        case "image": package.payload.outputCount == 1 ? String(localized: "1 image") : String(localized: "\(package.payload.outputCount) images")
        case "video": package.payload.outputCount == 1 ? String(localized: "1 video") : String(localized: "\(package.payload.outputCount) videos")
        case "audio": String(localized: "\(package.payload.outputCount) audio files")
        default: String(localized: "\(package.payload.outputCount) outputs")
        }
    }

    private var exactRouteLabel: String {
        let target = package.payload.target
        var values = [
            "Provider: \(target.provider.displayName)",
            "Transport: \(target.transport.rawValue)",
            "Endpoint: \(target.endpoint)",
        ]
        if let parameter = target.binding?.modelParam { values.append("Model parameter: \(parameter)") }
        return values.joined(separator: " · ")
    }

    @ViewBuilder
    private var pricing: some View {
        if let estimate = package.payload.estimate {
            Text("Estimated cost: \(Self.euro(estimate.eurAmount))")
                .interfaceFont(size: AppTheme.FontSize.xxs, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(AppTheme.Text.primaryColor)
        } else {
            Text("Price unknown")
                .interfaceFont(size: AppTheme.FontSize.xxs, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(AppTheme.Text.secondaryColor)
            Text("Provider charges apply. The cost is recorded only if the provider reports it.")
                .interfaceFont(size: AppTheme.FontSize.xxs)
                .foregroundStyle(AppTheme.Text.secondaryColor)
        }
    }

    @ViewBuilder
    private var routeEvidence: some View {
        if package.payload.routeReceipt.checks.isEmpty {
            Text("Route capabilities come from recorded reference data. No live check is recorded for this offering.")
                .interfaceFont(size: AppTheme.FontSize.xxs)
                .foregroundStyle(AppTheme.Text.secondaryColor)
        } else {
            ForEach(Array(package.payload.routeReceipt.checks.enumerated()), id: \.offset) { _, check in
                Text("\(checkLabel(check.scope)): \(check.observedAt) · \(check.source)")
                    .interfaceFont(size: AppTheme.FontSize.xxs)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .textSelection(.enabled)
            }
            Text("Catalog presence and schema checks do not establish output quality.")
                .interfaceFont(size: AppTheme.FontSize.xxs)
                .foregroundStyle(AppTheme.Text.secondaryColor)
        }
    }

    private var destinationLabel: String {
        GenerationDestinationPresentation.label(package.payload.destination, editor: editor)
    }

    private func checkLabel(_ scope: GenerationRouteReceipt.Scope) -> String {
        switch scope {
        case .modelCatalog: String(localized: "Model catalog checked")
        case .accountEntitlement: String(localized: "Account entitlement checked")
        case .toolSchema: String(localized: "Tool schema checked")
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func euro(_ amount: Double) -> String {
        let shown = EuroCents.displayed(amount).map { Double($0) / 100 } ?? amount
        return "€" + String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), shown)
    }
}

struct GenerationReferenceThumbnails: View {
    enum Style: Equatable {
        case compact
        case labeled
    }

    let package: GenerationPackageV1
    let style: Style
    var limit: Int? = nil

    var body: some View {
        WrapLayout(spacing: AppTheme.Spacing.xs, topAligned: true) {
            ForEach(Array(package.payload.references.indices.prefix(limit ?? Int.max)), id: \.self) { index in
                GenerationReferenceThumbnail(
                    package: package,
                    receipt: package.payload.references[index],
                    role: roleLabel(package.payload.referenceRoles[index]),
                    style: style
                )
            }
        }
    }

    private func roleLabel(_ role: String) -> String {
        switch role {
        case "source_video": String(localized: "Source video")
        case "start_frame": String(localized: "Start frame")
        case "end_frame": String(localized: "End frame")
        case "image_reference": String(localized: "Image reference")
        case "video_reference": String(localized: "Video reference")
        case "audio_reference": String(localized: "Audio reference")
        default: String(localized: "Reference")
        }
    }
}

private struct GenerationReferenceThumbnail: View {
    @Environment(EditorViewModel.self) private var editor
    @Environment(\.interfaceScale) private var interfaceScale

    let package: GenerationPackageV1
    let receipt: GenerationReferenceReceipt
    let role: String
    let style: GenerationReferenceThumbnails.Style

    @State private var loadedImage: NSImage?
    @State private var showsPreview = false

    private var asset: MediaAsset? {
        try? GenerationPackageInputs.resolveReference(receipt, package: package, editor: editor)
    }

    private var name: String {
        if let receiptName = MediaFilename.normalized(receipt.displayName),
           !MediaFilename.isContentAddressed(receiptName) {
            return receiptName
        }
        return asset?.userFacingFilename ?? String(localized: "Reference")
    }

    var body: some View {
        Button {
            if let asset, editor.mediaAssets.contains(where: { $0.id == asset.id }) {
                editor.selectMediaAsset(asset)
            } else { showsPreview = true }
        } label: {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                ZStack {
                    Rectangle().fill(AppTheme.Background.overlayColor)
                    if let image = asset?.thumbnail ?? loadedImage {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        Image(systemName: placeholderSymbol)
                            .interfaceFont(size: AppTheme.FontSize.md)
                            .foregroundStyle(AppTheme.Text.mutedColor)
                    }
                }
                .frame(
                    width: AppTheme.ComponentSize.generationReferenceWidth * interfaceScale,
                    height: AppTheme.ComponentSize.generationReferenceHeight * interfaceScale
                )
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.xs))
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.xs)
                        .strokeBorder(
                            AppTheme.Border.primaryColor,
                            lineWidth: AppTheme.BorderWidth.hairline
                        )
                )
                .background {
                    if GenerationBatchReviewSelfTest.isRequested || WorkspaceUIAcceptance.isRequested
                        || MusicvideoHostFlowAcceptance.isRequested {
                        AppRelaunchClickProbe(identifier: "generation-input.preview.\(receipt.assetID)",
                            acceptanceState: (asset?.thumbnail ?? loadedImage) != nil, acceptanceText: name)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .allowsHitTesting(false)
                    }
                }
                if style == .labeled {
                    Text("Input · \(role)")
                        .interfaceFont(size: AppTheme.FontSize.xxs, weight: AppTheme.FontWeight.medium)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(name)
                        .interfaceFont(size: AppTheme.FontSize.xxs)
                        .foregroundStyle(AppTheme.Text.mutedColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(
                width: AppTheme.ComponentSize.generationReferenceWidth * interfaceScale,
                alignment: .leading
            )
        }
        .buttonStyle(.plain)
        .disabled(asset == nil)
        .help(asset == nil ? "\(role): \(name) is unavailable" : "Open \(role.lowercased()): \(name)")
        .accessibilityLabel("Open \(role), \(name)")
        .popover(isPresented: $showsPreview) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                Text(name).interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                if let loadedImage {
                    Image(nsImage: loadedImage).resizable().scaledToFit()
                        .frame(maxWidth: AppTheme.Layout.chatColumnMax,
                            maxHeight: AppTheme.ComponentSize.agentDecisionMaxHeight)
                } else {
                    Text("Preview unavailable").interfaceFont(size: AppTheme.Typography.ui)
                }
            }
            .padding(AppTheme.Spacing.md)
        }
        .task(id: asset?.url) { await loadImageIfNeeded() }
    }

    private var placeholderSymbol: String {
        switch receipt.type {
        case ClipType.video.rawValue: "film"
        case ClipType.audio.rawValue: "waveform"
        default: "photo"
        }
    }

    private func loadImageIfNeeded() async {
        guard asset?.thumbnail == nil, let asset, asset.type == .image else {
            loadedImage = nil
            return
        }
        let url = asset.url
        let bytes = await Task.detached(priority: .utility) { () -> Data? in
            try? Data(contentsOf: url, options: .mappedIfSafe)
        }.value
        guard !Task.isCancelled, self.asset?.url == url else { return }
        loadedImage = bytes.flatMap { NSImage(data: $0) }
    }
}
