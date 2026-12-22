import NexGenEngine
import SwiftUI

struct AssetProvenanceSection: View {
    let asset: MediaAsset
    var mediaDetails = false
    @State private var expandedPrompt = false
    @State private var factsID = UUID()
    @Environment(EditorViewModel.self) private var editor
    private struct LoadIdentity: Equatable, Sendable {
        let assetID: String
        let input: GenerationInput?
        let home: URL?
        let url: URL
        let production: ProductionObjectNavigation.Context?
        let expectsProduction: Bool
    }
    private struct LoadedReceipt: Sendable {
        let identity: LoadIdentity
        let input: GenerationInput?
        let package: GenerationPackageV1?
        let failure: String?
        var projectReferences: [GenerationPackageInputs.ProjectReferenceStatus?] = []
    }
    @State private var loadedReceipt: LoadedReceipt?
    @State private var originalFailure: String?
    @State private var checkingOriginal = false

    private var loadIdentity: LoadIdentity {
        LoadIdentity(assetID: asset.id, input: asset.generationInput, home: editor.workingRoot,
            url: asset.url, production: ProductionObjectNavigation.Context(editor), expectsProduction: editor.usesProductionPlanningV2)
    }
    private var resolvedInput: GenerationInput? {
        asset.generationInput ?? (loadedReceipt?.identity == loadIdentity ? loadedReceipt?.input : nil)
    }
    private var loadFailure: String? { loadedReceipt?.identity == loadIdentity ? loadedReceipt?.failure : nil }

    private var package: GenerationPackageV1? {
        loadedReceipt?.identity == loadIdentity ? loadedReceipt?.package : nil
    }
    private var packageUnavailable: Bool {
        loadedReceipt?.identity == loadIdentity && loadedReceipt?.package == nil
    }

    private func projectReferenceStatus(_ index: Int) -> GenerationPackageInputs.ProjectReferenceStatus? {
        guard package != nil, let statuses = loadedReceipt?.projectReferences, statuses.indices.contains(index) else { return nil }
        return statuses[index]
    }

    private var events: [GenerationSpendEvent] {
        AssetProvenanceEvidence.events(for: resolvedInput, in: editor.generationLog.spendEvents)
    }

    var body: some View {
        Group {
            if mediaDetails {
                mediaFacts
                if let prompt = package?.payload.prompt ?? resolvedInput?.prompt, !prompt.isEmpty {
                    InspectorSection("Prompt") {
                        Text(prompt).interfaceFont(size: AppTheme.Typography.ui)
                            .foregroundStyle(AppTheme.Text.secondaryColor).textSelection(.enabled)
                            .lineLimit(expandedPrompt ? nil : 3)
                            .reviewAcceptanceProbe("media.asset.prompt", text: prompt)
                        Button(expandedPrompt ? "Show less" : "Show all") { expandedPrompt.toggle() }
                            .buttonStyle(InlineActionButtonStyle())
                            .reviewAcceptanceProbe("media.asset.prompt.expand", text: expandedPrompt ? "expanded" : "collapsed")
                    }
                }
                if let loadFailure {
                    Text(loadFailure).foregroundStyle(AppTheme.Status.errorColor).textSelection(.enabled)
                        .reviewAcceptanceProbe("asset.production-origin.error", text: loadFailure)
                }
                DisclosureSection("Technical details", probe: "media.asset.technical") { provenanceContent }
            } else { provenanceContent }
        }
        .task(id: loadIdentity) {
            let identity = loadIdentity
            originalFailure = nil
            expandedPrompt = false
            let work = Task.detached(priority: .utility) { () -> LoadedReceipt in
                do {
                    try Task.checkCancellation()
                    if identity.expectsProduction, identity.production == nil {
                        throw GateBlocked("The production project context is unavailable. Reopen this project before inspecting its source provenance.")
                    }
                    var input = identity.input
                    var package: GenerationPackageV1?
                    if input == nil, let context = identity.production,
                       let root = DataRootResolver.dataRoot(of: context.home),
                       FileManager.default.fileExists(atPath: root.appendingPathComponent(PipelineProductionAssemblyWriter.receiptPath).path) {
                        let receipt = try PlanningWriterIO.read(PipelineProductionAssemblyWriter.Receipt.self,
                            at: PipelineProductionAssemblyWriter.receiptPath, dataRoot: root)
                        if receipt.media.contains(where: { $0.mediaID == identity.assetID }) {
                            let origin = try ProductionObjectNavigation.verifiedOrigin(mediaID: identity.assetID, context: context)
                            input = origin?.input; package = origin?.package
                        }
                    }
                    guard let input else { return LoadedReceipt(identity: identity, input: nil, package: nil, failure: nil) }
                    guard let id = input.generationPackageID, let home = identity.home else {
                        return LoadedReceipt(identity: identity, input: input, package: nil, failure: nil)
                    }
                    let verified = try package ?? GenerationPackageV1.load(id: id, home: home)
                    guard AssetProvenanceEvidence.matches(verified, input: input) else {
                        throw GateBlocked("The stored generation receipt no longer matches this source revision.")
                    }
                    let projectReferences = verified.payload.references.map {
                        GenerationPackageInputs.projectReferenceStatus($0, package: verified, home: home)
                    }
                    try Task.checkCancellation()
                    return LoadedReceipt(identity: identity, input: input, package: verified, failure: nil,
                        projectReferences: projectReferences)
                } catch {
                    return LoadedReceipt(identity: identity, input: identity.input, package: nil, failure: error.localizedDescription)
                }
            }
            let loaded = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, loadIdentity == identity else { return }
            loadedReceipt = loaded
        }
    }

    private var provenanceContent: some View {
        Group {
            if let input = resolvedInput {
                InspectorSection("Origin") {
                    row("Model", ModelRegistry.displayName(for: input.model))
                    row("Model ID", input.model)
                    if let target = package?.payload.target {
                        row("Provider", target.provider.displayName)
                        row("Route", target.transport.rawValue.uppercased())
                    } else if let recorded = events.last {
                        row("Provider", recorded.provider.displayName)
                        row("Route", recorded.transport.rawValue.uppercased())
                    } else if let routing = input.productionRouting {
                        row("Provider", GenerationProvider(rawValue: routing.providerID)?.displayName ?? "Unknown")
                        row("Route", ProviderTransport(rawValue: routing.transportID)?.rawValue.uppercased() ?? "Unknown")
                    } else {
                        row("Provider", "Unknown — no recorded route")
                        row("Route", "Unknown")
                    }
                    if let created = input.createdAt { row("Created", created.formatted(date: .abbreviated, time: .shortened)) }
                    row("Generation receipt", package != nil ? "Verified" : input.generationPackageID == nil ? "Not recorded" : packageUnavailable ? "Unavailable" : "Loading…")
                    if let revision = package?.payload.promptRevisionID { row("Prompt revision", revision) }
                    if let prompt = package?.payload.prompt { row("Submitted prompt", prompt) }
                    if let loadFailure {
                        Text(loadFailure).foregroundStyle(AppTheme.Status.errorColor).textSelection(.enabled)
                            .reviewAcceptanceProbe("asset.production-origin.error", text: loadFailure)
                    }
                }
                InspectorSection("Input Revisions") {
                    let references = package?.payload.references ?? input.referenceReceipts ?? []
                    if references.isEmpty {
                        row("References", input.referenceReceipts == nil && package == nil ? "Unknown — no recorded revisions" : "Not applicable — no reference inputs")
                    }
                    ForEach(references.indices, id: \.self) { index in
                        let reference = references[index]
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                            Text(referenceName(reference, index: index))
                                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                            if let roles = package?.payload.referenceRoles, roles.indices.contains(index) {
                                row("Role", roles[index].replacingOccurrences(of: "_", with: " ").capitalized)
                            }
                            row("Source SHA-256", reference.sourceSHA256)
                            if reference.submittedSHA256 != reference.sourceSHA256 {
                                row("Submitted SHA-256", reference.submittedSHA256)
                            }
                            if GenerationPackageInputs.isProjectReference(reference) {
                                switch projectReferenceStatus(index) {
                                case .verified(let file)?:
                                    if file.type == .image {
                                        originalButton(reference.assetID) { showProjectOriginal(reference) }
                                    } else {
                                        row("Original", "In this project · " + file.path)
                                    }
                                case .missing?:
                                    row("Original", "Missing from this project")
                                case .changed?:
                                    row("Original", "Changed since this generation")
                                case .unverifiable?:
                                    row("Original", "Not verifiable for this generation")
                                case nil:
                                    row("Original", package == nil && !packageUnavailable && loadFailure == nil
                                        ? "Loading…" : "Unavailable without a verified generation receipt")
                                }
                            } else if let current = editor.mediaAssets.first(where: { $0.id == reference.assetID }) {
                                originalButton(current.id) { showOriginal(current, receipt: reference) }
                            } else {
                                row("Original", "Unavailable in this library")
                            }
                        }
                    }
                }
                if let originalFailure {
                    Text(originalFailure).foregroundStyle(AppTheme.Status.errorColor).textSelection(.enabled)
                        .reviewAcceptanceProbe("asset.original.error", text: originalFailure)
                }
                InspectorSection("Job and Cost") {
                    let jobs = Array(Set(events.compactMap(\.providerRequestId))).sorted()
                    row("Provider job", jobs.isEmpty ? "Not recorded" : jobs.joined(separator: "\n"))
                    let billed = events.filter { $0.kind == .charged }.compactMap(\.money).filter(\.isProviderBilled)
                    let reported = events.compactMap(\.providerCost)
                    if billed.isEmpty && reported.isEmpty {
                        row("Cost", "Unknown")
                    }
                    ForEach(billed.indices, id: \.self) { index in
                        row("Billed cost", money(billed[index]))
                    }
                    ForEach(reported.indices, id: \.self) { index in
                        row("Provider cost", "\(reported[index].amount.formatted(.number.precision(.fractionLength(0...2)))) \(reported[index].unit)")
                    }
                    if !billed.isEmpty {
                        row("Cost evidence", "Provider billing record")
                    } else if !reported.isEmpty {
                        row("Cost evidence", reported.map(\.source).joined(separator: "\n"))
                    }
                    if let estimate = package?.payload.estimate ?? events.first(where: { $0.kind == .reserved })?.money {
                        row("Estimate", money(estimate))
                    }
                }
            } else if let loadFailure {
                InspectorSection("Origin") { row("Source", "Unavailable — production provenance needs review")
                    Text(loadFailure).foregroundStyle(AppTheme.Status.errorColor).textSelection(.enabled)
                        .reviewAcceptanceProbe("asset.production-origin.error", text: loadFailure)
                }
            } else if loadedReceipt?.identity != loadIdentity {
                ProgressView("Reading source provenance…")
            } else {
                InspectorSection("Origin") {
                    row("Source", "Imported media")
                    row("Generation route", "Not applicable")
                }
            }
            if editor.usesProductionPlanningV2 { ProductionObjectLinksView(target: .media(asset.id)) }
        }
    }

    private var mediaFacts: some View {
        var rows: [(String, String)] = [("Type", asset.type.trackLabel)]
        if let width = asset.sourceWidth, let height = asset.sourceHeight { rows.append(("Size in pixels", "\(width) × \(height)")) }
        let attributes = try? FileManager.default.attributesOfItem(atPath: asset.url.path)
        if let size = attributes?[.size] as? NSNumber {
            rows.append(("File size", ByteCountFormatter.string(fromByteCount: size.int64Value, countStyle: .file)))
        }
        if let created = resolvedInput?.createdAt ?? attributes?[.creationDate] as? Date {
            rows.append(("Created", created.formatted(date: .abbreviated, time: .shortened)))
        }
        if let input = resolvedInput {
            rows.append(("Model", ModelRegistry.displayName(for: input.model)))
            let provider = package?.payload.target.provider.displayName ?? events.last?.provider.displayName
                ?? input.productionRouting.flatMap { GenerationProvider(rawValue: $0.providerID)?.displayName }
            rows.append(("Provider", provider ?? "Unknown — no recorded route"))
        }
        return AgentBlocksView(blocks: [.keyValue(title: nil, rows: rows)], messageID: factsID)
            .reviewAcceptanceProbe("media.asset.facts", text: rows.map { $0.0 + ": " + $0.1 }.joined(separator: "\n"))
    }

    private func showOriginal(_ current: MediaAsset, receipt: GenerationReferenceReceipt) {
        guard !checkingOriginal else { return }
        let identity = loadIdentity, id = current.id, url = current.url
        checkingOriginal = true; originalFailure = nil
        Task { @MainActor in
            defer { checkingOriginal = false }
            do {
                let hash = try await Task.detached(priority: .utility) { try FileDigest.sha256(of: url) }.value
                guard loadIdentity == identity, hash == receipt.sourceSHA256,
                      let original = editor.mediaAssets.first(where: { $0.id == id && $0.url == url }) else {
                    throw GateBlocked("The original input revision changed. Relink the recorded source before opening it.")
                }
                editor.selectMediaAsset(original)
            } catch { if loadIdentity == identity { originalFailure = error.localizedDescription } }
        }
    }

    private func showProjectOriginal(_ receipt: GenerationReferenceReceipt) {
        guard !checkingOriginal, let recorded = package, let home = editor.workingRoot else { return }
        let identity = loadIdentity
        checkingOriginal = true; originalFailure = nil
        Task { @MainActor in
            defer { checkingOriginal = false }
            do {
                let status = await Task.detached(priority: .utility) {
                    GenerationPackageInputs.projectReferenceStatus(receipt, package: recorded, home: home)
                }.value
                guard loadIdentity == identity, editor.workingRoot == home,
                      case .verified(let file)? = status, file.type == .image else {
                    throw GateBlocked(Self.projectOriginalFailure(status))
                }
                editor.openReferencePreview(ProjectReferenceImage(projectHome: home, path: file.path, name: file.name,
                    subject: .generationInput(assetID: file.id, sha256: file.sha256)))
            } catch { if loadIdentity == identity { originalFailure = error.localizedDescription } }
        }
    }

    private static func projectOriginalFailure(_ status: GenerationPackageInputs.ProjectReferenceStatus?) -> String {
        switch status {
        case .missing?: "The recorded project file is missing. Restore it before opening it."
        case .changed?: "The original input revision changed. Restore the recorded project file before opening it."
        default: "The original input can no longer be verified for this generation."
        }
    }

    private func originalButton(_ referenceID: String, action: @escaping () -> Void) -> some View {
        Button("Show Original", systemImage: "arrow.right", action: action)
            .buttonStyle(.inlineAction()).disabled(checkingOriginal)
            .background {
                if WorkspaceUIAcceptance.isRequested {
                    AppRelaunchClickProbe(identifier: "asset.\(asset.id).original.\(referenceID)", acceptanceState: !checkingOriginal)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                }
            }
    }

    private func referenceName(_ reference: GenerationReferenceReceipt, index: Int) -> String {
        if let name = MediaFilename.normalized(reference.displayName), !MediaFilename.isContentAddressed(name) { return name }
        return editor.mediaAssets.first(where: { $0.id == reference.assetID })?.libraryDisplayName ?? "Reference \(index + 1)"
    }

    private func money(_ value: GenerationMoney) -> String {
        guard value.nativeAmount.isFinite, value.nativeAmount >= 0 else { return "Unavailable" }
        return String(format: "%.2f", value.nativeAmount) + " " + value.nativeCurrency
    }

    private func row(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text(label)
                .interfaceFont(size: AppTheme.Typography.metadata)
                .foregroundStyle(AppTheme.Text.secondaryColor)
            Text(value)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if WorkspaceUIAcceptance.isRequested {
                AppRelaunchClickProbe(identifier: "asset.\(asset.id).origin.\(label)", acceptanceText: value)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
        }
    }
}
