import Accessibility
import Foundation
import NexGenEngine
import Observation

@Observable
@MainActor
final class AgentService {

    private var apiKey: String = "" {
        didSet {
            if apiKey != oldValue { apiKeyRevision &+= 1 }
            noteBackendReadiness()
        }
    }
    /// Counts the different keys this session has used; reading the same key again changes nothing.
    private var apiKeyRevision = 0
    private var apiKeyObserver: NSObjectProtocol?
    private var backendObserver: NSObjectProtocol?
    private var claudeStatusObserver: NSObjectProtocol?
    private var apiKeyGeneration = 0
    private var isLoadingAPIKey = false
    private let hostFollowUpReadinessOverride: (@MainActor () -> AgentStreamError?)?
    private let embeddedHostFollowUpSender: (@MainActor (String, [[String: Any]]) -> Bool)?
    private let runtimeAdapterFactory: (@MainActor (AgentBackend) -> (any AgentRuntimeAdapter)?)?
    private let runtimeReadinessOverride: (@MainActor () -> AgentStreamError?)?
    private let runtimeHostContextOverride: (@MainActor () throws -> AgentRuntimeHostContext)?
    private let modelCatalogStore: AnthropicModelCatalogStore
    private let modelDiscoveryTransport: AnthropicModelsAPI.Transport
    private var modelDiscoveryGeneration = 0
    private let apiKeyLoader: @Sendable () async -> String?

    private(set) var backend: AgentBackend { didSet { noteBackendReadiness() } }
    private(set) var claudeStatus: ClaudeCodeLocator.Status? { didSet { noteBackendReadiness() } }
    @ObservationIgnored private var backendWasReady = false
    @ObservationIgnored var onBackendReady: (@MainActor () -> Void)?
    private(set) var isCheckingAPIKey = true
    private(set) var isCheckingClaude = false
    private var claudeStatusGeneration = 0

    init(
        backend: AgentBackend = AgentBackendPreference.selected,
        refreshBackendStatusOnInit: Bool = true,
        hostFollowUpReadinessOverride: (@MainActor () -> AgentStreamError?)? = nil,
        embeddedHostFollowUpSender: (@MainActor (String, [[String: Any]]) -> Bool)? = nil,
        runtimeAdapterFactory: (@MainActor (AgentBackend) -> (any AgentRuntimeAdapter)?)? = nil,
        runtimeReadinessOverride: (@MainActor () -> AgentStreamError?)? = nil,
        runtimeHostContextOverride: (@MainActor () throws -> AgentRuntimeHostContext)? = nil,
        modelCatalogDefaults: UserDefaults = .standard,
        modelDiscoveryTransport: @escaping AnthropicModelsAPI.Transport = AnthropicModelsAPI.liveTransport,
        apiKeyLoader: @escaping @Sendable () async -> String? = { AnthropicKeychain.load() },
        toolExecutorFactory: (@MainActor (EditorViewModel) -> ToolExecutor)? = nil
    ) {
        self.backend = backend
        let store = AnthropicModelCatalogStore(defaults: modelCatalogDefaults)
        self.modelCatalogStore = store
        self.modelDiscoveryTransport = modelDiscoveryTransport
        self.apiKeyLoader = apiKeyLoader
        self.toolExecutorFactory = toolExecutorFactory
        self.availableModels = store.cachedModels()
        self.model = store.storedModelID
        self.modelFamily = store.storedFamily
        self.claudeCodeModel = store.claudeCodeModel
        self.hostFollowUpReadinessOverride = hostFollowUpReadinessOverride
        self.embeddedHostFollowUpSender = embeddedHostFollowUpSender
        self.runtimeAdapterFactory = runtimeAdapterFactory
        self.runtimeReadinessOverride = runtimeReadinessOverride
        self.runtimeHostContextOverride = runtimeHostContextOverride
        apiKeyObserver = NotificationCenter.default.addObserver(
            forName: .anthropicAPIKeyChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reloadAPIKey()
            }
        }
        backendObserver = NotificationCenter.default.addObserver(
            forName: .agentBackendChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.cancel()
                self.backend = AgentBackendPreference.selected
                self.claudeStatusGeneration &+= 1
                self.isCheckingClaude = false
                self.refreshBackendStatus()
            }
        }
        claudeStatusObserver = NotificationCenter.default.addObserver(
            forName: .claudeCodeStatusChanged,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let status = notification.object as? ClaudeCodeLocator.Status
            MainActor.assumeIsolated {
                guard let status else { return }
                self?.applyClaudeCodeStatus(status)
            }
        }
        if refreshBackendStatusOnInit {
            refreshBackendStatus()
        }
    }

    func applyClaudeCodeStatus(_ status: ClaudeCodeLocator.Status) {
        guard backend == .claudeCode else { return }
        claudeStatusGeneration &+= 1
        claudeStatus = status
        isCheckingClaude = false
        if status.isAuthenticated, case .authenticationRequired? = streamError {
            streamError = nil
        }
    }

    private func noteBackendReadiness() {
        let ready = canStream
        guard ready != backendWasReady else { return }
        backendWasReady = ready
        if ready { onBackendReady?() }
    }

    func reloadAPIKey() {
        apiKeyGeneration &+= 1
        let generation = apiKeyGeneration
        isCheckingAPIKey = true
        isLoadingAPIKey = true
        modelListIsCurrent = false
        invalidateModelDiscovery()
        let loader = apiKeyLoader
        Task { [weak self] in
            let key = await Task.detached(priority: .utility) {
                await loader() ?? ""
            }.value
            guard let self, self.apiKeyGeneration == generation else { return }
            self.isLoadingAPIKey = false
            self.apiKey = key
            self.apiKeyGeneration &+= 1
            self.isCheckingAPIKey = false
            self.modelListIsCurrent = false
            self.invalidateModelDiscovery()
            if !key.isEmpty { await self.refreshModelCatalog() }
        }
    }

    /// A list fetched with another key must never become the current one.
    private func invalidateModelDiscovery() {
        modelDiscoveryGeneration &+= 1
        isDiscoveringModels = false
    }

    /// Never blocks the chat: a failed discovery keeps the last successful list.
    func refreshModelCatalog() async {
        await refreshModelCatalog(apiKey: apiKey)
    }

    func refreshModelCatalog(apiKey key: String) async {
        // The stored key is stale until the key being loaded replaces it.
        guard !key.isEmpty, !isLoadingAPIKey else { return }
        modelDiscoveryGeneration &+= 1
        let generation = modelDiscoveryGeneration
        let keyGeneration = apiKeyGeneration
        isDiscoveringModels = true
        let transport = modelDiscoveryTransport
        let result: Result<[AnthropicModelInfo], Error>
        do {
            result = .success(try await AnthropicModelsAPI.fetchAll(apiKey: key, transport: transport))
        } catch {
            result = .failure(error)
        }
        guard modelDiscoveryGeneration == generation, apiKeyGeneration == keyGeneration else { return }
        isDiscoveringModels = false
        switch result {
        case .success(let models):
            availableModels = models
            modelListIsCurrent = true
            modelDiscoveryError = nil
            modelCatalogStore.saveCatalog(models)
        case .failure(let error):
            modelDiscoveryError = error.localizedDescription
            Log.agent.notice("model discovery failed: \(error.localizedDescription)")
        }
    }

    isolated deinit {
        if let token = apiKeyObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = backendObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = claudeStatusObserver {
            NotificationCenter.default.removeObserver(token)
        }
    }

    var hasApiKey: Bool { !apiKey.isEmpty }

    var isCheckingBackend: Bool {
        switch backend {
        case .anthropicAPI: return isCheckingAPIKey && !hasApiKey
        case .claudeCode: return isCheckingClaude && claudeStatus?.isAuthenticated != true
        case .codexAppServer: return false
        }
    }

    var backendStatusCheckLabel: String {
        switch backend {
        case .anthropicAPI: return "Checking Anthropic API key…"
        case .claudeCode: return "Checking Claude Code…"
        case .codexAppServer: return "Checking Codex…"
        }
    }

    var canStream: Bool {
        runtimeReadinessError == nil
    }

    private var runtimeReadinessError: AgentStreamError? {
        if let runtimeReadinessOverride { return runtimeReadinessOverride() }
        switch backend {
        case .anthropicAPI:
            return hasApiKey ? nil : .upstream("Add an Anthropic API key in Settings to start.")
        case .claudeCode:
            return claudeStatus?.isAuthenticated == true
                ? nil
                : .upstream(setupPrompt + " Agent settings.")
        case .codexAppServer:
            guard CodexAppServerContract.isAcceptanceRun else {
                return .upstream(
                    "Codex remains unavailable until isolation and transcript replay pass approved Actions acceptance."
                )
            }
            return CodexAppServerLocator.executable(
                environment: ProcessInfo.processInfo.environment,
                fileManager: .default
            ) == nil
                ? .upstream("Install Codex CLI \(CodexAppServerContract.cliVersion) before running the approved acceptance workflow.")
                : nil
        }
    }

    var setupPrompt: String {
        switch backend {
        case .anthropicAPI:
            return "Add an Anthropic API key in"
        case .claudeCode where isCheckingClaude:
            return "Checking Claude Code in"
        case .claudeCode where claudeStatus?.found != true:
            return "Install Claude Code in"
        case .claudeCode:
            return "Sign in to Claude Code in"
        case .codexAppServer:
            return "Codex is not available in"
        }
    }

    var backendSetupMessage: String {
        switch backend {
        case .anthropicAPI:
            return "Add an Anthropic API key to use the AI chat."
        case .claudeCode where claudeStatus?.found != true:
            return "Install Claude Code to use the AI chat."
        case .claudeCode:
            return "Sign in to Claude Code to use the AI chat."
        case .codexAppServer:
            return "Codex is not available until its isolated runtime passes approved Actions acceptance."
        }
    }

    func refreshBackendStatus() {
        if ProcessInfo.processInfo.environment["NGV_DIAGNOSTIC_REPLAY"] != nil
            || WorkspaceUIAcceptance.isRequested {
            isCheckingAPIKey = false
            isCheckingClaude = false
            claudeStatus = .init(executableURL: nil, version: "offline-replay", isAuthenticated: true)
            return
        }
        switch backend {
        case .anthropicAPI:
            reloadAPIKey()
        case .claudeCode:
            isCheckingClaude = true
            Task { await refreshClaudeCodeStatus() }
        case .codexAppServer:
            isCheckingClaude = false
        }
    }

    private func refreshClaudeCodeStatus() async {
        claudeStatusGeneration &+= 1
        let generation = claudeStatusGeneration
        isCheckingClaude = true
        let status = await Task.detached(priority: .utility) {
            ClaudeCodeLocator.status()
        }.value
        guard backend == .claudeCode, claudeStatusGeneration == generation else { return }
        claudeStatus = status
        isCheckingClaude = false
    }

    /// Discovered (or last cached) models as the provider listed them.
    private(set) var availableModels: [AnthropicModelInfo]
    private(set) var isDiscoveringModels = false
    private(set) var modelDiscoveryError: String?
    /// True once this session discovered the list; until then the cache cannot retire a stored id.
    private(set) var modelListIsCurrent = false
    /// The user's choice, persisted as a plain model id.
    private(set) var model: String?
    private(set) var modelFamily: String?

    func selectModel(_ info: AnthropicModelInfo) {
        model = info.id
        modelFamily = info.family
        modelCatalogStore.storedModelID = info.id
        modelCatalogStore.storedFamily = info.family
    }

    /// The model of the Claude subscription, by alias.
    private(set) var claudeCodeModel: ClaudeCodeModel

    func selectClaudeCodeModel(_ model: ClaudeCodeModel) {
        claudeCodeModel = model
        modelCatalogStore.claudeCodeModel = model
    }

    private func selectClient() -> (any AgentClient)? {
        guard hasApiKey, let selected = effectiveModel else { return nil }
        return AnthropicClient(apiKey: apiKey, model: selected)
    }

    var effectiveModel: AnthropicModelInfo? {
        AnthropicModelSelection.resolve(
            storedID: model,
            storedFamily: modelFamily,
            models: availableModels,
            listIsCurrent: modelListIsCurrent
        )
    }

    /// The list offered in the picker; a stored id the stale cache lacks stays selectable.
    var pickerModels: [AnthropicModelInfo] {
        guard let selected = effectiveModel,
              !availableModels.contains(where: { $0.id == selected.id }) else { return availableModels }
        return availableModels + [selected]
    }

    var sessions: [ChatSession] = []
    var currentSessionId: UUID?
    var messages: [AgentMessage] = [] {
        didSet {
            projectedTranscript = nil
            captureDiagnosticTranscript()
        }
    }

    @ObservationIgnored
    private var projectedTranscript: AgentTranscriptState?

    /// Kept until a message, the running turn or the open approval changes.
    var transcript: AgentTranscriptState {
        let shown = self.messages, openApprovalID = pendingGateApproval?.id
        if let current = projectedTranscript, current.isStreaming == isStreaming, current.openApprovalID == openApprovalID {
            return current
        }
        let current = AgentTranscriptState(messages: shown, isStreaming: isStreaming, openApprovalID: openApprovalID)
        projectedTranscript = current
        return current
    }

    @ObservationIgnored
    private var projectGenerationID = UUID()

    @ObservationIgnored
    private var hostTurnReferences: [UUID: AgentHostTurnReference] = [:]
    private(set) var activityStartedAt: Date?
    private(set) var activityLastEventAt: Date?
    private(set) var activitySessionID: UUID?
    private(set) var activityEvents: [AgentActivityEvent] = []
    private(set) var activityBaselineMessageID: UUID?
    private var activityTask: AgentTurnActivity?
    private(set) var stoppedAgent = false
    /// The last sign that the running agent works, also while it writes one long answer.
    private(set) var activityLifeSignAt: Date?
    /// True once a running turn gave no sign of life for the whole limit.
    private(set) var agentIsUnresponsive = false
    private var endedTurnFailure: String?
    @ObservationIgnored
    private var responseWatch: Task<Void, Never>?
    @ObservationIgnored
    private var responseCheckedAt: Date?
    @ObservationIgnored
    private var responseCountsFrom: Date?
    @ObservationIgnored
    private var activeModelRecordID: UUID?

    private static let responseCheckInterval: TimeInterval = 5
    private static let sleptAfterSeconds: TimeInterval = 60

    func recordLifeSign(at now: Date = Date()) {
        guard activitySessionID == currentSessionId, isStreaming else { return }
        if agentIsUnresponsive { agentIsUnresponsive = false }
        if let last = activityLifeSignAt, now.timeIntervalSince(last) < 1 { return }
        activityLifeSignAt = now
    }

    /// Tools the app is executing right now, by the chat that called them; an announced call is not yet one.
    @ObservationIgnored
    private var runningHostTools: [UUID: UUID] = [:]

    func hostToolStarted(for sessionID: UUID?) -> UUID? {
        guard let sessionID else { return nil }
        let id = UUID()
        runningHostTools[id] = sessionID
        return id
    }

    func hostToolEnded(_ id: UUID?) {
        if let id { runningHostTools[id] = nil }
    }

    /// Codex writes long tool inputs without a sign; its process and connection report their own end.
    private var silenceProvesFailure: Bool {
        switch backend {
        case .claudeCode, .anthropicAPI: true
        case .codexAppServer: false
        }
    }

    func checkAgentResponds(at now: Date = Date()) {
        guard isStreaming, activitySessionID == currentSessionId, let startedAt = activityStartedAt else { return }
        let slept = responseCheckedAt.map { now.timeIntervalSince($0) > Self.sleptAfterSeconds } ?? false
        responseCheckedAt = now
        if slept || runningHostTools.values.contains(where: { $0 == activitySessionID }) { responseCountsFrom = now }
        guard silenceProvesFailure, !agentIsUnresponsive else { return }
        let signal = [activityLifeSignAt, responseCountsFrom].compactMap { $0 }.max()
        guard AgentActivityTiming(startedAt: startedAt, lastEventAt: activityLastEventAt, lifeSignAt: signal)
            .isLost(at: now) else { return }
        agentIsUnresponsive = true
        announceTurnFailure()
    }

    private func watchAgentResponds() {
        responseWatch?.cancel()
        responseCheckedAt = nil
        responseCountsFrom = nil
        responseWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.responseCheckInterval))
                guard !Task.isCancelled, let self, self.isStreaming else { return }
                self.checkAgentResponds()
            }
        }
    }

    private func noteTurnEnded() {
        responseWatch?.cancel()
        responseWatch = nil
        agentIsUnresponsive = false
        guard activitySessionID == currentSessionId, case .upstream(let message)? = streamError else { return }
        endedTurnFailure = message
        announceTurnFailure()
    }

    private func announceTurnFailure() {
        guard let turnFailure else { return }
        AccessibilityNotification.Announcement(turnFailure).post()
    }

    /// What stopped the current turn, in words for the user; nil while it works and for problems outside a turn.
    var turnFailure: String? {
        guard activitySessionID == currentSessionId else { return nil }
        if isStreaming {
            guard agentIsUnresponsive else { return nil }
            let minutes = AgentActivityTiming.lostAfterSeconds / 60
            return String(localized: "The agent stopped responding: no sign of activity for \(minutes) minutes. Saved work is kept.")
        }
        guard let endedTurnFailure, case .upstream(let message)? = streamError, message == endedTurnFailure else { return nil }
        return message + String(localized: " Saved work is kept.")
    }

    /// The phase a failed turn was working on.
    var failedTurnPhase: String? { turnFailure == nil ? nil : activityTask?.phase }

    var canContinueInterruptedTurn: Bool {
        turnFailure != nil && !isComposerBlocked && !hasPendingHostFollowUp && (isStreaming || endedTurnFailure != Self.refusalMessage)
    }

    @discardableResult
    func continueInterruptedTurn() -> Bool {
        guard canContinueInterruptedTurn else { return false }
        let task = activityTask
        // The files of the interrupted request go along, resolved for this Mac.
        let files = messages.last { message in
            message.role == .user && message.blocks.contains { if case .text = $0 { return true }; return false }
        }?.mentions ?? []
        if isStreaming { cancel() }
        let names = files.map { "@" + $0.displayName }.joined(separator: ", ")
        return send(
            text: "The previous turn ended before the work was finished. Read the project state, keep everything already saved and continue the same task."
                + (files.isEmpty ? "" : " Files of this task: " + names),
            mentions: files, hidden: true, taskActivity: task
        )
    }

    var currentModelRecords: [AgentTurnModelRecord] {
        sessions.first { $0.id == currentSessionId }?.modelRecords ?? []
    }

    private func beginModelRecord(inputMessageID: UUID, sessionID: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        var record = AgentTurnModelRecord(inputMessageID: inputMessageID, connection: backend.runtimeID.rawValue)
        switch backend {
        case .claudeCode:
            record.clientVersion = claudeStatus?.version
            record.requestedModel = claudeCodeModel.displayName
        case .anthropicAPI:
            record.requestedModel = effectiveModel?.id
        case .codexAppServer:
            record.clientVersion = CodexAppServerContract.cliVersion
        }
        activeModelRecordID = inputMessageID
        sessions[index].modelRecords = (sessions[index].modelRecords ?? []).filter { $0.inputMessageID != inputMessageID } + [record]
    }

    private func updateModelRecord(sessionID: UUID?, _ change: (inout AgentTurnModelRecord) -> Void) {
        guard let activeModelRecordID,
              let index = sessions.firstIndex(where: { $0.id == sessionID }),
              let record = sessions[index].modelRecords?.lastIndex(where: { $0.inputMessageID == activeModelRecordID }) else { return }
        change(&sessions[index].modelRecords![record])
    }

    func recordActivity(_ label: String? = nil) {
        guard activitySessionID == currentSessionId, isStreaming else { return }
        let now = Date()
        recordLifeSign(at: now)
        activityLastEventAt = now
        if let label {
            activityEvents = AgentActivityEvent.appending(.init(at: now, label: label), to: activityEvents)
        }
    }

    func recordToolActivity(id: String, tool: String, inputJSON: String) {
        guard activitySessionID == currentSessionId, isStreaming else { return }
        let now = Date()
        recordLifeSign(at: now)
        activityLastEventAt = now
        activityEvents = AgentActivityEvent.startingCall(id: id, tool: tool, inputJSON: inputJSON, at: now, in: activityEvents)
    }

    /// Announced calls run one after another; this is the one that runs now.
    func startToolActivity(id: String) {
        guard activitySessionID == currentSessionId, isStreaming else { return }
        let now = Date()
        recordLifeSign(at: now)
        activityLastEventAt = now
        activityEvents = AgentActivityEvent.executing(id: id, in: activityEvents)
    }

    func completeToolActivity(id: String?, tool: String, failed: Bool, continuesTurn: Bool, detail: String?) {
        guard activitySessionID == currentSessionId, isStreaming else { return }
        let now = Date()
        recordLifeSign(at: now)
        activityLastEventAt = now
        activityEvents = AgentActivityEvent.completingCall(id: id, tool: tool, failed: failed,
            continuesTurn: continuesTurn, detail: detail, at: now, in: activityEvents)
    }

    var isStreaming: Bool = false {
        didSet {
            captureDiagnosticTranscript()
            guard ProcessInfo.processInfo.environment["NGV_DIAGNOSTIC_REPLAY"] == nil else { return }
            if oldValue, !isStreaming, let started = activityStartedAt {
                let seconds = Date().timeIntervalSince(started)
                addWorkTime(seconds, to: .turn, sessionID: activitySessionID)
                updateModelRecord(sessionID: activitySessionID) { $0.seconds = seconds }
                activeModelRecordID = nil
            }
            if oldValue, !isStreaming { noteTurnEnded() }
            if oldValue, !isStreaming {
                // A turn finished: flush its messages into the active chat and mark the document edited
                // (`onSessionsChanged`) so ⌘S / the close-warning actually persists the transcript AND
                // the chat's claudeSessionId — the runtime backend has no post-turn sync of its own,
                // unlike kickOffStream. Then re-read the engine artifacts it may have written.
                syncMessagesIntoCurrentSession()
                onSessionsChanged?()
                Task { @MainActor [weak self] in
                    await self?.editor?.refreshEngineState()
                    self?.editor?.settleSentBriefEdits()
                }
            }
            if !isStreaming, !hostFollowUpStartInProgress,
               currentGateFollowUp != nil {
                Task { @MainActor [weak self] in await self?.preparePendingGateFollowUp() }
            }
            if !isStreaming, !hostFollowUpStartInProgress,
               currentSpendFollowUp != nil {
                Task { @MainActor [weak self] in self?.resumePendingSpendFollowUp() }
            }
        }
    }
    var streamError: AgentStreamError?
    var onSessionsChanged: (@MainActor () -> Void)?

    var draft: String = "" {
        didSet { persistComposerDraft() }
    }
    var mentions: [AgentMention] = [] {
        didSet { persistComposerDraft() }
    }

    /// A starter or pack function staged in the composer as a colored pill: its full prompt is hidden
    /// from the text field, keeping the composer clean. On send the prompt is composed with any typed
    /// note into the outgoing message. Only one may be pending; staging another replaces it.
    var pendingFunction: PendingFunction? {
        didSet { persistComposerDraft() }
    }

    typealias PendingFunction = AgentTask

    private struct ComposerState {
        let draft: String
        let mentions: [AgentMention]
        let pendingFunction: PendingFunction?
        let height: Double
        let wantsFocus: Bool
    }

    @ObservationIgnored
    private var composerStates: [UUID: ComposerState] = [:]

    private static let composerHeightPreferenceKey = "agentComposerHeight"

    private static var preferredComposerHeight: Double {
        let minimum = Double(AppTheme.ComponentSize.agentComposerMinHeight)
        let maximum = Double(AppTheme.ComponentSize.agentComposerMaxHeight)
        let stored = UserDefaults.standard.object(forKey: composerHeightPreferenceKey) as? NSNumber
        return min(maximum, max(minimum, stored?.doubleValue ?? minimum))
    }

    var composerHeight: Double = AgentService.preferredComposerHeight {
        didSet {
            UserDefaults.standard.set(composerHeight, forKey: Self.composerHeightPreferenceKey)
        }
    }

    private var composerWantsFocus = false

    var composerShouldFocus: Bool { composerWantsFocus }

    /// Builds the outgoing message from a staged function's full prompt and the free-typed note. A
    /// completion-style prompt (trailing space, e.g. "Generate an AI video of ") absorbs the note
    /// inline to finish the sentence; a full-instruction prompt takes the note as a trailing line.
    nonisolated static func composedFunctionMessage(prompt: String, note: String) -> String {
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if prompt.hasSuffix(" ") {
            return (prompt + trimmedNote).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trimmedNote.isEmpty else { return prompt }
        return prompt + "\n\n" + trimmedNote
    }

    /// The one dialog currently owning the composer input surface.
    private(set) var pendingDialog: AgentDialog? {
        didSet {
            captureDiagnosticTranscript()
            guard oldValue?.id != pendingDialog?.id else { return }
            trackDecisionWait("dialog", sessionID: pendingDialog.flatMap { dialogOrigins[$0.id]?.chatSessionID })
            clearSavedDecision(id: oldValue?.id)
            dialogChoiceSelections = [:]
            dialogDraft = AgentDialogDraft()
            dialogSubmissionError = nil
            withheldImages = nil
            submittingDialogID = nil
            if pendingDialog == nil { activeIntakeDraftKey = nil }
        }
    }

    @ObservationIgnored
    private var dialogOrigins: [String: ToolCallOrigin] = [:]

    @ObservationIgnored
    private var dialogActivities: [String: AgentTurnActivity] = [:]

    /// The reopened question whose save carries no task.
    @ObservationIgnored
    private var restoredWithoutTask: String?

    @ObservationIgnored
    private(set) var oneTimeModelChoices: [OneTimeModelChoice] = [] {
        didSet {
            guard Set(oldValue.map(\.modelID)) != Set(oneTimeModelChoices.map(\.modelID)) else { return }
            NotificationCenter.default.post(name: .projectModelChoicesChanged, object: self)
        }
    }

    /// Per presented generation batch, the jobs of its entries that reserved a one-time choice, by batch item.
    @ObservationIgnored
    private var oneTimeBatchJobs: [String: [String: UUID]] = [:]

    @ObservationIgnored
    private var diagnosticCaptureScheduled = false

    func captureDiagnosticTranscript() {
        guard !diagnosticCaptureScheduled, HangDiagnosticRecorder.shared.recordsContent else { return }
        diagnosticCaptureScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            diagnosticCaptureScheduled = false
            HangDiagnosticTranscript.capture(messages: messages, streaming: isStreaming,
                                             sessionID: currentSessionId, dialog: pendingDialog,
                                             spend: pendingSpendApproval, project: editor?.diagnosticProjectContext)
        }
    }

    func restoreDiagnosticTranscript(_ state: HangDiagnosticTranscript) throws {
        guard ProcessInfo.processInfo.environment["NGV_DIAGNOSTIC_REPLAY"] != nil else { return }
        abandonDialog()
        clearSpendApproval(cancelling: true)
        currentSessionId = state.sessionID
        messages = state.messages
        isStreaming = state.streaming
        if let dialog = state.dialog { try presentDialog(dialog) }
        pendingSpendApproval = state.spend
    }

    func presentDialog(
        _ dialog: AgentDialog,
        origin: ToolCallOrigin = .direct,
        intakeKey: WorkflowIntakeDraftKey? = nil
    ) throws {
        guard pendingDialog == nil,
              pendingSpendApproval == nil,
              editor?.generationBatchCoordinator.pending == nil,
              pendingSpendOperation == nil,
              pendingGateApproval == nil,
              nativeGateMutationID == nil else {
            throw ToolError(
                "The composer already has a host-owned decision. Do not replace or duplicate it; stop and wait for the user."
            )
        }
        var dialog = dialog
        if dialog.purpose == .chatClarification, let batchID = dialog.imageBatchID, let editor {
            guard dialog.fileIntake == nil, dialog.workflowDecision == nil,
                  let question = dialog.generatedImageQuestion, question.batchID == batchID else {
                throw ToolError("This image question needs a completed image batch in the current project and phase.")
            }
            dialog = AgentDialog(id: dialog.id, title: dialog.title, symbol: dialog.symbol, intro: dialog.intro,
                costHint: dialog.costHint, confirmLabel: dialog.confirmLabel, textField: nil, sections: [], imageBatchID: batchID)
            dialog.generatedImageQuestion = question
            editor.generatedImageQuestion = question
        }
        let saved = sessions.first { $0.id == currentSessionId }?.decision
        activeIntakeDraftKey = intakeKey
        dialogSubmissionError = nil
        dialogOrigins[dialog.id] = origin
        dialogActivities[dialog.id] = taskActivity(from: origin)
        // An answer reaches no external session, so nothing would resume it.
        if origin.chatSessionID != nil { suspendToolCalls(from: origin) }
        pendingDialog = dialog
        if let preselected = dialog.generatedImageQuestion?.preselected, !preselected.isEmpty {
            dialogChoiceSelections[GeneratedImageQuestion.selectionKey] = preselected
        }
        if let intakeKey, let saved, saved.intakeKey == intakeKey,
           saved.dialog.hasSameControls(as: dialog), origin == .direct {
            dialogDraft = saved.draft
            dialogChoiceSelections = saved.selections
        }
        editor?.agentPanelVisible = true
        // The variants are cards in the Treatment workspace, so the choice opens beside them.
        if dialog.workflowDecision == .treatmentVariant { editor?.revealReviewSurface(for: "treatment") }
    }

    /// A newer one-time choice for the same session and task replaces the older one.
    func rememberOneTimeModelChoice(_ choice: OneTimeModelChoice) {
        oneTimeModelChoices.removeAll { $0.sessionID == choice.sessionID && $0.task == choice.task }
        oneTimeModelChoices.append(choice)
    }

    /// The one-time model for a generation job of the task in this session. The job reserves it until its result,
    /// so another job, such as the next entry of the same batch, routes as usual meanwhile.
    func reserveOneTimeModelChoice(for task: GenerationTask, sessionID: UUID?, job: UUID) -> String? {
        guard let index = oneTimeModelChoices.firstIndex(where: {
            $0.sessionID == sessionID && $0.task == task && $0.reservedBy == nil
        }) else { return nil }
        oneTimeModelChoices[index].reservedBy = job
        return oneTimeModelChoices[index].modelID
    }

    /// A job's result: success ends the one-time choices it reserved; a failure, decline or cancellation releases
    /// them for the retry.
    func finishOneTimeModelJob(_ job: UUID, succeeded: Bool) {
        if succeeded {
            oneTimeModelChoices.removeAll { $0.reservedBy == job }
        } else {
            for index in oneTimeModelChoices.indices where oneTimeModelChoices[index].reservedBy == job {
                oneTimeModelChoices[index].reservedBy = nil
            }
        }
    }

    /// A presented batch holds its entries' jobs, by batch item, until it settles.
    func holdOneTimeModelJobs(_ jobs: [String: UUID], forBatch batchID: String) {
        let reserving = jobs.filter { entry in oneTimeModelChoices.contains { $0.reservedBy == entry.value } }
        guard !reserving.isEmpty else { return }
        oneTimeBatchJobs[batchID] = reserving
    }

    /// A batch item's result arrived, also after its batch settled.
    func completeGenerationBatchItem(_ itemID: String, batchID: String) {
        guard let job = oneTimeBatchJobs[batchID]?.removeValue(forKey: itemID) else { return }
        finishOneTimeModelJob(job, succeeded: true)
    }

    func abandonDialog() {
        if let dialog = pendingDialog { dialogActivities.removeValue(forKey: dialog.id) }
        if let dialog = pendingDialog,
           let origin = dialogOrigins.removeValue(forKey: dialog.id) {
            prepareToolCallsForFollowUp(from: origin)
        }
        pendingDialog = nil
    }

    private func abandonSessionDialog() {
        guard pendingDialog?.purpose != .workflowIntake else { return }
        abandonDialog()
    }

    @ObservationIgnored
    private var nativeGateMutationID: UUID?

    func beginNativeGateMutation() -> UUID? {
        guard nativeGateMutationID == nil, !isComposerBlocked else { return nil }
        let id = UUID()
        nativeGateMutationID = id
        recordApprovalEvidence(GateApprovalEvidence(kind: .untracked, phases: nil, recordedAt: Date()))
        return id
    }

    private static func evidence(for approval: GateApproval) -> GateApprovalEvidence {
        if let phases = approval.resetPhases {
            return GateApprovalEvidence(kind: .rewound, phases: phases, reason: approval.notes, recordedAt: Date())
        }
        guard let fingerprint = approval.artifactFingerprint else {
            return GateApprovalEvidence(kind: .untracked, phases: [approval.phase], recordedAt: Date())
        }
        return GateApprovalEvidence(kind: .approved, phases: [approval.phase], sha256: fingerprint.sha256,
            text: ArtifactLineDiff.verifiedText(path: fingerprint.path, sha256: fingerprint.sha256,
                dataRoot: approval.dataRoot),
            recordedAt: Date())
    }

    func endNativeGateMutation(_ id: UUID) {
        guard nativeGateMutationID == id else { return }
        nativeGateMutationID = nil
    }

    private(set) var dialogSubmissionError: String?
    /// The image question behind a card that shows no images yet.
    private struct WithheldImages {
        let dialog: AgentDialog
        /// What the agent has to do first; nil while the app still checks.
        let request: String?
        let token = UUID()
    }
    @ObservationIgnored
    private var withheldImages: WithheldImages?
    private(set) var submittingDialogID: String?

    @MainActor
    struct IdentityIntakeContext {
        private let editor: EditorViewModel
        private let root: URL?
        private let key: String?
        private let generation: UUID?
        private let session: UUID?
        private let pendingID: String?
        private let submissionID: String?

        init(editor: EditorViewModel, service: AgentService) {
            self.editor = editor
            root = editor.workingRoot; key = editor.openWorkingCopyKey; generation = editor.openWorkingCopyGeneration
            session = service.currentSessionId; pendingID = service.pendingDialog?.id; submissionID = service.submittingDialogID
        }

        func matches(_ service: AgentService) -> Bool {
            service.editor === editor && editor.workingRoot == root && editor.openWorkingCopyKey == key
                && editor.openWorkingCopyGeneration == generation && service.currentSessionId == session
                && service.pendingDialog?.id == pendingID && service.submittingDialogID == submissionID
        }
    }

    /// Choice selection for the pending dialog, shared so the compact card AND the canvas projection
    /// (A3, #124 — highlighted timeline ranges) read and write the SAME state: a click on a projected
    /// range selects its choice here, and the card's chip reflects it. Keyed by sectionId → option ids.
    var dialogChoiceSelections: [String: Set<String>] = [:] {
        didSet { persistDecisionDraft() }
    }

    /// The pending dialog's canvas projection, or nil when there's nothing to project (plain card).
    var pendingDialogProjection: AgentDialog.Projection? {
        guard let p = pendingDialog?.projection, !p.isEmpty else { return nil }
        return p
    }

    /// Round-trip from the timeline: a click on a projected candidate range selects the choice whose
    /// `rangeRef` matches it (single-select — one range picked at a time). No-op if no section
    /// references this range.
    func selectDialogRange(_ rangeId: String) {
        guard let dialog = pendingDialog else { return }
        for section in dialog.sections {
            guard case .choices(let options, _) = section.kind,
                  let choice = options.first(where: { $0.rangeRef == rangeId }) else { continue }
            chooseDialogOption(choice.id, in: section.id)
        }
    }

    /// Selects one answer from outside the card; like a click in the card it replaces a typed answer it excludes.
    func chooseDialogOption(_ optionID: String, in sectionID: String) {
        guard let dialog = pendingDialog, let section = dialog.sections.first(where: { $0.id == sectionID }) else { return }
        dialogChoiceSelections[sectionID] = [optionID]
        if dialog.typingExcludesChoosing(section) { dialogDraft.customValues[sectionID] = nil }
    }

    /// The range id currently selected via a projected choice, if any — the timeline draws it as the
    /// active candidate.
    var selectedDialogRangeId: String? {
        guard let dialog = pendingDialog else { return nil }
        for section in dialog.sections {
            guard case .choices(let options, _) = section.kind else { continue }
            let picked = dialogChoiceSelections[section.id] ?? []
            if let choice = options.first(where: { picked.contains($0.id) && $0.rangeRef != nil }) {
                return choice.rangeRef
            }
        }
        return nil
    }

    /// The ONE dialog-submit handler (audit #3): every presented `AgentDialog` routes here and is
    /// dispatched by its `purpose`. `.chatClarification` composes the structured chat message (the
    /// existing path); `.generationIntent` composes the result into an intent line and hands it to the
    /// generation handler (the music-shaping dialog is this purpose — its bespoke path collapses into
    /// this one). Kept on `AgentService` so no surface re-implements dialog submission.
    func submitDialog(_ dialog: AgentDialog, result: AgentDialogResult) {
        if dialog.purpose == .generationIntent {
            submitGenerationIntent(dialog, result: result)
            return
        }
        guard submittingDialogID == nil, pendingDialog?.id == dialog.id else { return }
        if dialog.purpose == .workflowIntake, dialog.fileIntake?.attachAs == "script", !result.fileURLs.isEmpty,
           !result.direction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            dialogSubmissionError = "Choose one story source: a file or pasted text."
            return
        }
        guard let editor, withheldImages != nil || dialog.showsImages else {
            submitVerifiedDialog(dialog, result: result)
            return
        }
        if withheldImages != nil {
            // A closed card would leave no way back while the agent cannot be reached.
            if isStreaming { dialogSubmissionError = String(localized: "Wait for the current task to finish.") }
            else if let error = runtimeReadinessError { dialogSubmissionError = error.localizedDescription }
            else { cancelDialog() }
            return
        }
        submittingDialogID = dialog.id
        let context = IdentityIntakeContext(editor: editor, service: self)
        let selected = result.selectedOptionIDs[GeneratedImageQuestion.selectionKey] ?? []
        Task { [weak self] in
            var checked: CheckedImages?, failure: String?
            do { checked = try await Self.checkImages(of: dialog, selected: selected, editor: editor) }
            catch { failure = error.localizedDescription }
            guard let self, self.submittingDialogID == dialog.id else { return }
            let isCurrent = context.matches(self)
            self.submittingDialogID = nil
            guard isCurrent else { return }
            guard let images = checked, images.unchecked.isEmpty else {
                self.withholdImages(of: checked?.dialog ?? dialog, unchecked: checked?.unchecked ?? [], failure: failure)
                return
            }
            if let current = images.dialog.generatedImageQuestion, let shown = dialog.generatedImageQuestion,
               current.outputs.map(\.mark) != shown.outputs.map(\.mark) {
                self.showImages(of: images.dialog, from: dialog)
                self.dialogSubmissionError = String(localized: "The checks of these images changed. Review the marks and confirm again.")
                return
            }
            self.submitVerifiedDialog(images.dialog, result: result)
        }
    }

    private typealias CheckedImages = (dialog: AgentDialog, unchecked: [(title: String, id: String)])

    /// The question with what the recorded looks say now, and its images no look covers.
    private static func checkImages(of dialog: AgentDialog, selected: Set<String>, editor: EditorViewModel) async throws -> CheckedImages {
        if let question = dialog.generatedImageQuestion {
            try await question.validate(editor: editor, selected: selected)
            let current = try question.rejudged()
            var checked = dialog
            checked.generatedImageQuestion = current
            return (checked, current.unchecked)
        }
        let assets = dialog.imageChoices.compactMap { id in editor.mediaAssets.first { $0.id == id } }
        guard assets.count == dialog.imageChoices.count else {
            throw ToolError(String(localized: "An image of this question is no longer in Media."))
        }
        return (dialog, try await GeneratedImageQuestion.unchecked(assets, editor: editor).map { (title: $0.name, id: $0.id) })
    }

    /// Shows a question whose images were just checked; the user's choice stays where a mark is unchanged.
    private func showImages(of dialog: AgentDialog, from earlier: AgentDialog) {
        withheldImages = nil
        pendingDialog = dialog
        guard let current = dialog.generatedImageQuestion, let shown = earlier.generatedImageQuestion else { return }
        editor?.generatedImageQuestion = current
        let key = GeneratedImageQuestion.selectionKey
        dialogChoiceSelections[key] = current.carrying(dialogChoiceSelections[key] ?? [], from: shown)
    }

    /// Takes the images off the card; its one action hands the agent what they need first.
    private func withholdImages(of dialog: AgentDialog, unchecked: [(title: String, id: String)], failure: String?) {
        pendingDialog = dialog.withholdingImages(intro: String(localized: "The AI has to check these images before you can decide. It asks again after that."))
        withheldImages = .init(dialog: dialog, request: GeneratedImageQuestion.lookRequest(unchecked)
            ?? "The app could not check these images: \(failure ?? "unknown reason") Read get_project_state and resolve that first.")
        editor?.generatedImageQuestion = nil
        dialogSubmissionError = failure
    }

    /// A reopened question shows its images only after they were checked against the open project.
    private func checkRestoredImages(of dialog: AgentDialog, editor: EditorViewModel) {
        let home = editor.workingRoot
        var shown = dialog
        if let home { shown.generatedImageQuestion = dialog.generatedImageQuestion?.rebased(to: home) }
        let earlier = shown, withheld = WithheldImages(dialog: earlier, request: nil)
        withheldImages = withheld
        submittingDialogID = dialog.id
        editor.generatedImageQuestion = nil
        Task { [weak self] in
            await editor.refreshEngineState()
            var checked: CheckedImages?, failure: String?
            do { checked = try await Self.checkImages(of: earlier, selected: [], editor: editor) }
            catch { failure = error.localizedDescription }
            guard let self, self.withheldImages?.token == withheld.token else { return }
            guard editor.workingRoot == home else {
                self.checkRestoredImages(of: earlier, editor: editor)
                return
            }
            self.submittingDialogID = nil
            if let checked, checked.unchecked.isEmpty { self.showImages(of: checked.dialog, from: earlier) }
            else { self.withholdImages(of: checked?.dialog ?? earlier, unchecked: checked?.unchecked ?? [], failure: failure) }
        }
    }

    private func submitVerifiedDialog(_ dialog: AgentDialog, result: AgentDialogResult) {
        if dialog.purpose == .captionRevision {
            guard let plan = dialog.captionRevision, let editor else { return }
            let session = currentSessionId
            submittingDialogID = dialog.id
            Task { [weak self, weak editor] in
                guard let self, let editor else { return }
                defer { if self.submittingDialogID == dialog.id { self.submittingDialogID = nil } }
                do {
                    let count = try await plan.apply(selected: result.selectedOptionIDs["caption-revision"] ?? [], editor: editor) {
                        self.pendingDialog?.id == dialog.id && self.submittingDialogID == dialog.id
                            && self.currentSessionId == session && self.editor === editor
                    }
                    self.dialogSubmissionError = nil
                    self.pendingDialog = nil
                    if self.dialogOrigins[dialog.id] == .direct {
                        self.dialogOrigins.removeValue(forKey: dialog.id)
                        self.dialogActivities.removeValue(forKey: dialog.id)
                        editor.mediaPanelToast = MediaPanelToast(
                            message: plan.wordRemoval == nil ? "Applied \(count) selected caption changes." : "Applied speech cuts and updated affected captions.",
                            kind: .success
                        )
                        return
                    }
                    self.sendDialogResponse(dialog, result: result,
                        agentContext: "The host applied exactly \(count) selected changes in one undoable operation. This caption revision task is complete; do not apply or propose further changes.")
                } catch {
                    if self.pendingDialog?.id == dialog.id { self.dialogSubmissionError = error.localizedDescription }
                }
            }
            return
        }
        if dialog.purpose == .mediaOrganization {
            guard let plan = dialog.mediaOrganization, let editor else { return }
            do {
                let count = try plan.apply(selected: result.selectedOptionIDs["organization"] ?? [], editor: editor)
                dialogSubmissionError = nil
                pendingDialog = nil
                sendDialogResponse(dialog, result: result,
                    agentContext: "The host applied exactly \(count) selected media changes in one undoable operation. The organization task is complete; do not apply further changes.")
            } catch { dialogSubmissionError = error.localizedDescription }
            return
        }
        if dialog.purpose == .modelChoice {
            guard let plan = dialog.modelChoice, let editor, let toolExecutor else { return }
            do {
                guard toolExecutor.modelCatalog.isLoaded else { throw ModelCatalog.stillLoading }
                let index = try toolExecutor.modelIndex()
                let decision = try plan.decision(from: result.selectedOptionIDs, index: index)
                guard plan.apply(decision, editor: editor) else {
                    throw ToolError(String(
                        localized: "Preferred models kept. Choose This Time Only to use the model without replacing them."
                    ))
                }
                if let choice = plan.oneTimeChoice(
                    for: decision, sessionID: dialogOrigins[dialog.id]?.chatSessionID ?? currentSessionId
                ) {
                    rememberOneTimeModelChoice(choice)
                }
                dialogSubmissionError = nil
                pendingDialog = nil
                sendDialogResponse(dialog, result: result, agentContext: plan.agentContext(for: decision))
            } catch { dialogSubmissionError = error.localizedDescription }
            return
        }
        if dialog.purpose == .storyDecision {
            guard let plan = dialog.storyDecision, let editor, let toolExecutor else { return }
            submittingDialogID = dialog.id
            dialogSubmissionError = nil
            let context = IdentityIntakeContext(editor: editor, service: self)
            Task { [weak self] in
                var saved: String?, failure: String?
                do {
                    saved = try await toolExecutor.applyStoryDecision(plan, selections: result.selectedOptionIDs,
                        customValues: result.customValues, editor: editor)
                } catch { failure = error.localizedDescription }
                guard let self, self.submittingDialogID == dialog.id else { return }
                let isCurrent = context.matches(self)
                self.submittingDialogID = nil
                guard isCurrent else { return }
                if let failure { self.dialogSubmissionError = failure; return }
                self.pendingDialog = nil
                self.sendDialogResponse(dialog, result: result, agentContext: saved)
            }
            return
        }
        if dialog.purpose == .workflowIntake,
           let role = dialog.fileIntake?.attachAs,
           let conflict = intakeRoleConflict(role, urls: result.fileURLs) {
            dialogSubmissionError = "\(conflict.name) is already assigned as \(Self.intakeRoleLabel(conflict.role))."
            return
        }
        if dialog.purpose == .workflowIntake, let editor {
            do {
                try editor.pipelineAgentHarness.validateWorkflowIntake(
                    dialogID: dialog.id,
                    editor: editor
                )
            } catch {
                dialogSubmissionError = error.localizedDescription
                return
            }
        }
        if dialog.purpose == .chatClarification, let editor {
            do {
                try editor.pipelineAgentHarness.guardAgentDecision(
                    dialog,
                    editor: editor
                )
                let selectedOptionIDs = result.selectedOptionIDs.isEmpty
                    ? dialog.submittedSelections(dialogChoiceSelections, customValues: result.customValues) : result.selectedOptionIDs
                try editor.pipelineAgentHarness.recordAgentDecision(
                    dialog,
                    result: result,
                    selectedOptionIDs: selectedOptionIDs
                )
                var answered = result
                answered.selectedOptionIDs = selectedOptionIDs
                if dialog.workflowDecision == .scenePlanWaiver {
                    try editor.pipelineAgentHarness.recordScenePlanAnswer(dialog, result: answered, editor: editor)
                } else {
                    try editor.pipelineAgentHarness.recordPhaseAnswer(dialog, result: answered, editor: editor)
                }
                if let question = dialog.generatedImageQuestion,
                   let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) {
                    try question.recordAnswered(dataRoot: root)
                }
                if let question = dialog.generatedImageQuestion, editor.generatedImageQuestion?.batchID == question.batchID {
                    editor.generatedImageQuestion?.regenerating = result.selectedOptionIDs[GeneratedImageQuestion.selectionKey] ?? []
                }
            } catch {
                dialogSubmissionError = error.localizedDescription
                return
            }
        }
        submittingDialogID = dialog.id
        dialogSubmissionError = nil
        if dialog.purpose == .chatClarification {
            pendingDialog = nil
        }
        // Host workflow inputs never become individual chat turns.
        switch dialog.fileIntake?.attachAs {
        case "lyrics", "script":
            attachTextSidecar(dialog.fileIntake!.attachAs!, dialog: dialog, result: result)
            return
        case "character", "location":
            attachIdentityAssets(dialog.fileIntake!.attachAs!, dialog: dialog, result: result)
            return
        case "style":
            attachStyleRefs(dialog: dialog, result: result)
            return
        case "song":
            Task {
                await attachSongFromDialog(dialog: dialog, result: result)
            }
            return
        default:
            break
        }
        switch dialog.purpose {
        case .chatClarification:
            guard !result.fileURLs.isEmpty else {
                sendDialogResponse(dialog, result: result)
                return
            }
            Task { [weak self] in
                guard let self else { return }
                let imported = await self.importDialogFiles(result.fileURLs)
                self.sendDialogResponse(
                    dialog,
                    result: result,
                    attached: imported.mentions,
                    presentedAttachmentNames: imported.mentions.map(\.displayName),
                    userNotice: imported.failureNotice,
                    agentContext: imported.failureContext
                )
            }
        case .generationIntent, .mediaOrganization, .captionRevision, .modelChoice, .storyDecision:
            break
        case .workflowIntake:
            completeWorkflowIntake(
                dialog,
                result: result,
                didProvideMaterial: Self.didProvideWorkflowMaterial(result)
            )
        }
    }

    private func submitGenerationIntent(_ dialog: AgentDialog, result: AgentDialogResult) {
        guard let sink = onGenerationDialogIntent, sink.dialogID == dialog.id else { return }
        sink.handle(Self.intentLine(from: dialog, result: result))
    }

    func completeDialog(_ dialog: AgentDialog) {
        guard pendingDialog?.id == dialog.id,
              submittingDialogID == nil,
              dialog.purpose == .workflowIntake,
              dialog.fileIntake?.required != true,
              dialog.fileIntake?.completionLabel != nil else { return }
        guard dialog.permitsCompletion(hasFiles: !dialogDraft.fileURLs.isEmpty,
                                       direction: dialogDraft.direction, isSubmitting: false) else {
            dialogSubmissionError = "Attach or clear the current item before continuing."
            return
        }
        dialogSubmissionError = nil
        completeWorkflowIntake(dialog, result: nil, didProvideMaterial: false)
    }

    /// Write a copied text-sidecar intake into its deterministic project location.
    private func attachTextSidecar(_ kind: String, dialog: AgentDialog, result: AgentDialogResult) {
        let sourceURL = result.fileURLs.first
        // Resolve the pipeline DATA ROOT the same way the workflow tools do (workingRoot may be the
        // package home; the sidecar dirs live under <home>/pipeline). No project ⇒ don't drop the answer.
        guard let editor, let workingRoot = editor.workingRoot,
              let dataRoot = DataRootResolver.dataRoot(of: workingRoot)
        else {
            sendDialogFailure(
                dialog,
                result: result,
                notice: "Save the project before attaching \(kind)."
            )
            return
        }
        // Accept either an uploaded file or pasted text; neither means the optional step was skipped.
        let content: String
        if let src = sourceURL {
            guard let text = try? String(contentsOf: src, encoding: .utf8) else {
                sendDialogFailure(
                    dialog,
                    result: result,
                    notice: "Couldn't read \(userFacingFilename(for: src)). Use a UTF-8 .txt or .md file.",
                    agentContext: "The host couldn't read the \(kind) file because it isn't UTF-8 text. Ask for a .txt or .md file."
                )
                return
            }
            content = text
        } else {
            let pasted = result.direction
            guard !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                sendDialogResponse(
                    dialog,
                    result: result,
                    agentContext: "No \(kind) was provided; the user skipped it. Proceed without \(kind)."
                )
                return
            }
            content = pasted
        }
        let relDir: String, filename: String
        switch kind {
        case "lyrics": (relDir, filename) = ("lyrics", "lyrics.txt")
        default: (relDir, filename) = ("import", "script.md")  // "script"
        }
        let dir = dataRoot.appendingPathComponent(relDir, isDirectory: true)
        do {
            if kind == "script", editor.usesProductionPlanningV2, dialog.purpose == .workflowIntake {
                if let source = sourceURL {
                    try PipelineStorySourceWriter.confirmImportedSource(from: source, editor: editor)
                } else {
                    try PipelineStorySourceWriter.confirmPastedSource(text: content, editor: editor)
                }
            } else {
                if let key = editor.openWorkingCopyKey {
                    try ProjectWorkingCopy.markDirty(key: key)
                }
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try content.write(to: dir.appendingPathComponent(filename), atomically: true, encoding: .utf8)
            }
        } catch {
            sendDialogFailure(
                dialog,
                result: result,
                notice: "Couldn't attach \(kind): \(error.localizedDescription)",
                agentContext: "The host couldn't attach the \(kind): \(error.localizedDescription)."
            )
            return
        }
        assignIntakeRole(kind, urls: result.fileURLs)
        editor.onPipelineChanged?()
        sendDialogResponse(
            dialog,
            result: result,
            presentedAttachmentNames: result.fileURLs.map { userFacingFilename(for: $0) }
        )
    }

    /// Copy prepared character/location reference images into the bible-anchor convention
    /// `import/<characters|locations>/<slug>/` (copy, never move), keyed by the identity name the user
    /// typed. This is the brownfield path: the bible-agent (K5) adopts these as identity anchors, so the
    /// pipeline stays consistent with the user's prepared assets instead of inventing new ones.
    private func attachIdentityAssets(_ kind: String, dialog: AgentDialog, result: AgentDialogResult) {
        guard !result.fileURLs.isEmpty else {
            sendDialogFailure(
                dialog,
                result: result,
                notice: "Choose at least one reference image."
            )
            return
        }
        guard let editor, let workingRoot = editor.workingRoot,
              let dataRoot = DataRootResolver.dataRoot(of: workingRoot) else {
            sendDialogFailure(
                dialog,
                result: result,
                notice: "Save the project before attaching \(kind) references."
            )
            return
        }
        let name = result.direction.trimmingCharacters(in: .whitespacesAndNewlines)
        let slug = Self.identitySlug(name)
        guard !slug.isEmpty else {
            sendDialogFailure(
                dialog,
                result: result,
                notice: "Enter a usable \(kind) name before attaching references.",
                agentContext: "The host couldn't attach the \(kind) because no usable name was given. Ask for its name, then re-present the dialog."
            )
            return
        }
        let category = kind == "location" ? "locations" : "characters"
        let dir = dataRoot.appendingPathComponent("import").appendingPathComponent(category).appendingPathComponent(slug)
        do {
            if let key = editor.openWorkingCopyKey {
                try ProjectWorkingCopy.markDirty(key: key)
            }
        } catch {
            sendDialogFailure(
                dialog,
                result: result,
                notice: "Couldn't attach \(kind) references: \(error.localizedDescription)",
                agentContext: "The host couldn't attach the \(kind) \"\(name)\": \(error.localizedDescription)."
            )
            return
        }
        let urls = result.fileURLs
        let preferred = preferredFilenames(for: urls)
        let context = IdentityIntakeContext(editor: editor, service: self)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let receipt = try await Task.detached(priority: .userInitiated) {
                    try Self.copyFilesWithReceipt(
                        urls,
                        into: dir,
                        preferredFilenames: preferred
                    )
                }.value
                do {
                    try Task.checkCancellation()
                    guard context.matches(self) else { throw Self.identityIntakeChanged() }
                    if dialog.purpose == .workflowIntake {
                        try editor.pipelineAgentHarness.validateWorkflowIntake(
                            dialogID: dialog.id, editor: editor, materialAlreadyApplied: true
                        )
                        guard self.intakeRoleConflict(kind, urls: urls) == nil else { throw Self.identityIntakeChanged() }
                    }
                } catch {
                    try receipt.removeCreatedFiles()
                    throw error
                }
                let copied = receipt.names
                try ConfirmedIdentityAssetStoreV1.recordIntake(
                    role: kind == "location" ? .location : .character,
                    identityName: name,
                    identitySlug: slug,
                    paths: copied.map {
                        "import/\(category)/\(slug)/\($0)"
                    },
                    dataRoot: dataRoot
                )
                self.assignIntakeRole(kind, urls: urls)
                editor.onPipelineChanged?()
                let noun = kind == "location" ? "Location" : "Character"
                self.sendDialogResponse(
                    dialog,
                    result: result,
                    presentedAttachmentNames: urls.map { self.userFacingFilename(for: $0) },
                    agentContext: "\(noun) \"\(name)\" attached: \(copied.count) reference image\(copied.count == 1 ? "" : "s") "
                        + "in import/\(category)/\(slug)/. This is a BROWNFIELD anchor — the bible-agent adopts it; "
                        + "keep this identity consistent across the pipeline and don't invent a different one."
                )
            } catch {
                guard context.matches(self) else { return }
                self.sendDialogFailure(
                    dialog,
                    result: result,
                    notice: "Couldn't attach \(kind) references: \(error.localizedDescription)",
                    agentContext: "The host couldn't attach the \(kind) \"\(name)\": \(error.localizedDescription)."
                )
            }
        }
    }

    /// A filesystem-safe slug for an identity folder name: lowercased, non-alphanumerics collapsed to
    /// single hyphens, trimmed. "Claude Mouse" -> "claude-mouse".
    nonisolated static func identitySlug(_ name: String) -> String {
        var out = ""
        var lastDash = false
        for ch in name.lowercased() {
            if ch.isLetter || ch.isNumber {
                out.append(ch)
                lastDash = false
            } else if !lastDash {
                out.append("-")
                lastDash = true
            }
        }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    private func attachSongFromDialog(
        dialog: AgentDialog,
        result: AgentDialogResult
    ) async {
        guard let src = result.fileURLs.first else {
            sendDialogFailure(
                dialog,
                result: result,
                notice: "Choose a track before continuing."
            )
            return
        }
        guard let editor, let workingRoot = editor.workingRoot,
              let dataRoot = DataRootResolver.dataRoot(of: workingRoot) else {
            sendDialogFailure(
                dialog,
                result: result,
                notice: "Save the project before attaching a song."
            )
            return
        }
        guard AudioProjectLayout.audioExtensions.contains(src.pathExtension.lowercased()) else {
            sendDialogFailure(
                dialog,
                result: result,
                notice: "Choose a .wav, .mp3, .m4a, .aiff, .flac, or .aac audio file.",
                agentContext: "The selected song isn't a supported audio file; use .wav, .mp3, .m4a, .aiff, .flac, or .aac."
            )
            return
        }
        do {
            let filename = userFacingFilename(for: src)
            let attached = try await editor.attachProjectSong(
                from: src,
                dataRoot: dataRoot,
                replace: true,
                originalFilename: filename,
                declaration: .init(packName: editor.declaredPluginName, binding: editor.declaredPluginBinding,
                    productionContract: editor.declaredProductionContract)
            )
            let routing: String
            if let next = editor.projectState?.nextPhaseName, next != "analysis" {
                routing = "The pipeline is still on \"\(next)\" — settle that and get it approved first; "
                    + "analysis is gated behind it."
            } else {
                routing = "Run run_phase(\"analysis\") to measure it."
            }
            sendDialogResponse(
                dialog,
                result: result,
                presentedAttachmentNames: [attached.filename],
                agentContext: "Song placed in audio/ (\(attached.filename)). \(routing)"
            )
        } catch {
            sendDialogFailure(
                dialog,
                result: result,
                notice: "Couldn't attach the song: \(error.localizedDescription)",
                agentContext: "The host couldn't place the song in audio/: \(error.localizedDescription)."
            )
        }
    }

    /// Copy loose style-reference images into the project's `import/` — a brownfield look source the
    /// production-design agent (K2) curates. No name: these are unstructured mood/style refs.
    private func attachStyleRefs(dialog: AgentDialog, result: AgentDialogResult) {
        guard !result.fileURLs.isEmpty else {
            sendDialogResponse(
                dialog,
                result: result,
                agentContext: "No style references were provided; the user skipped them. Production design can develop the look from the brief."
            )
            return
        }
        guard let editor, let workingRoot = editor.workingRoot,
              let dataRoot = DataRootResolver.dataRoot(of: workingRoot)
        else {
            sendDialogFailure(
                dialog,
                result: result,
                notice: "Save the project before attaching style references."
            )
            return
        }
        let dir = dataRoot.appendingPathComponent("import", isDirectory: true)
        do {
            if let key = editor.openWorkingCopyKey {
                try ProjectWorkingCopy.markDirty(key: key)
            }
        } catch {
            sendDialogFailure(
                dialog,
                result: result,
                notice: "Couldn't attach style references: \(error.localizedDescription)",
                agentContext: "The host couldn't attach the style references: \(error.localizedDescription)."
            )
            return
        }
        let urls = result.fileURLs
        let preferred = preferredFilenames(for: urls)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let copied = try await Task.detached(priority: .userInitiated) {
                    try Self.copyFilesUniquely(
                        urls,
                        into: dir,
                        preferredFilenames: preferred
                    )
                }.value
                self.assignIntakeRole("style", urls: urls)
                editor.onPipelineChanged?()
                self.sendDialogResponse(
                    dialog,
                    result: result,
                    presentedAttachmentNames: urls.map { self.userFacingFilename(for: $0) },
                    agentContext: "\(copied.count) style reference\(copied.count == 1 ? "" : "s") attached in import/. "
                        + "The production-design agent (K2) curates these as the style source."
                )
            } catch {
                self.sendDialogFailure(
                    dialog,
                    result: result,
                    notice: "Couldn't attach style references: \(error.localizedDescription)",
                    agentContext: "The host couldn't attach the style references: \(error.localizedDescription)."
                )
            }
        }
    }

    private func intakeRoleConflict(
        _ requestedRole: String,
        urls: [URL]
    ) -> (name: String, role: String)? {
        guard let editor, !urls.isEmpty else { return nil }
        let selected = Set(urls.map { $0.standardizedFileURL.resolvingSymlinksInPath() })
        for asset in editor.mediaAssets where selected.contains(
            asset.url.standardizedFileURL.resolvingSymlinksInPath()
        ) {
            guard let assigned = editor.mediaManifest.intakeRoleByAssetID[asset.id],
                  assigned != requestedRole else { continue }
            return (asset.libraryDisplayName, assigned)
        }
        return nil
    }

    private func assignIntakeRole(_ role: String, urls: [URL]) {
        guard let editor, !urls.isEmpty else { return }
        let selected = Set(urls.map { $0.standardizedFileURL.resolvingSymlinksInPath() })
        for asset in editor.mediaAssets where selected.contains(
            asset.url.standardizedFileURL.resolvingSymlinksInPath()
        ) {
            editor.mediaManifest.intakeRoleByAssetID[asset.id] = role
        }
    }

    private func userFacingFilename(for url: URL) -> String {
        let target = url.standardizedFileURL.resolvingSymlinksInPath()
        return editor?.mediaAssets.first {
            $0.url.standardizedFileURL.resolvingSymlinksInPath() == target
        }?.userFacingFilename ?? MediaFilename.display(
            originalFilename: nil,
            name: "",
            storageURL: url
        )
    }

    private func preferredFilenames(for urls: [URL]) -> [URL: String] {
        Dictionary(urls.map { ($0, userFacingFilename(for: $0)) }) { first, _ in first }
    }

    nonisolated private static func intakeRoleLabel(_ role: String) -> String {
        switch role {
        case "song": "the project track"
        case "lyrics": "lyrics"
        case "script": "existing story"
        case "character": "a character reference"
        case "location": "a location reference"
        case "style": "a style reference"
        default: role
        }
    }

    /// Copy files into `dir` (copy, never move), choosing a free name for each so nothing is ever
    /// overwritten — collisions with files ALREADY in `dir` (e.g. a reference from an earlier session)
    /// and within this batch both get a `-2`/`-3` suffix. A file already sitting at its destination is
    /// kept as-is. Returns the destination names. One routine for every image intake.
    nonisolated static func copyFilesUniquely(
        _ urls: [URL],
        into dir: URL,
        preferredFilenames: [URL: String] = [:]
    ) throws -> [String] {
        try copyFilesWithReceipt(urls, into: dir, preferredFilenames: preferredFilenames).names
    }

    struct CopyReceipt: Sendable {
        let names: [String]
        let createdURLs: [URL]

        nonisolated func removeCreatedFiles() throws {
            var failure: (any Error)?
            for url in createdURLs.reversed() {
                do { try FileManager.default.removeItem(at: url) }
                catch { if failure == nil { failure = error } }
            }
            if let failure { throw failure }
        }
    }

    private nonisolated static func identityIntakeChanged() -> ToolError {
        ToolError("The project or this request changed while the reference images were added. Add them again.")
    }

    nonisolated static func copyFilesWithReceipt(
        _ urls: [URL], into dir: URL, preferredFilenames: [URL: String] = [:]
    ) throws -> CopyReceipt {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var used = Set((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
        var copied: [String] = []
        var created: [URL] = []
        do {
            for src in urls {
                let preferred = MediaFilename.storageFilename(
                    preferredFilenames[src] ?? src.lastPathComponent,
                    matchingExtension: src.pathExtension
                ) ?? src.lastPathComponent
                let inPlace = dir.appendingPathComponent(preferred)
                if src.standardizedFileURL == inPlace.standardizedFileURL {
                    used.insert(preferred)
                    copied.append(preferred)
                    continue
                }
                let ext = src.pathExtension
                let base = URL(fileURLWithPath: preferred)
                    .deletingPathExtension().lastPathComponent
                var name = preferred
                var n = 2
                while used.contains(name) {
                    name = ext.isEmpty ? "\(base)-\(n)" : "\(base)-\(n).\(ext)"
                    n += 1
                }
                let destination = dir.appendingPathComponent(name)
                try fm.copyItem(at: src, to: destination)
                used.insert(name)
                copied.append(name)
                created.append(destination)
            }
        } catch {
            try CopyReceipt(names: copied, createdURLs: created).removeCreatedFiles()
            throw error
        }
        return CopyReceipt(names: copied, createdURLs: created)
    }

    /// Extract `[Section]` markers (one per line, e.g. `[Chorus]`) from lyrics text, in order.
    nonisolated static func lyricsSectionMarkers(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.count > 2, t.hasPrefix("["), t.hasSuffix("]") else { return nil }
            let inner = t.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
            return inner.isEmpty ? nil : inner
        }
    }

    /// Captures durable dialog-file imports and their visible failures.
    private struct DialogFileImport {
        var mentions: [AgentMention] = []
        var failures: [String] = []

        var failureContext: String? {
            guard !failures.isEmpty else { return nil }
            return "The host couldn't import: \(failures.joined(separator: "; ")). These files were not attached."
        }

        var failureNotice: String? {
            guard !failures.isEmpty else { return nil }
            return failures.joined(separator: "\n")
        }
    }

    private func importDialogFiles(_ urls: [URL]) async -> DialogFileImport {
        guard let editor, !urls.isEmpty else { return DialogFileImport() }
        var imported = DialogFileImport()
        var mentions: [AgentMention] = []
        var assets: [MediaAsset] = []
        var pendingURLs: [URL] = []
        for url in urls {
            let target = url.standardizedFileURL.resolvingSymlinksInPath()
            if let existing = editor.mediaAssets.first(where: {
                $0.url.standardizedFileURL.resolvingSymlinksInPath() == target
            }) {
                assets.append(existing)
            } else {
                pendingURLs.append(url)
            }
        }
        if !pendingURLs.isEmpty {
            let summary = await editor.importFinderItems(pendingURLs, into: nil)
            for assetID in summary.assetIDs {
                if let asset = editor.mediaAssets.first(where: { $0.id == assetID }) {
                    assets.append(asset)
                }
            }
            if let failure = summary.failure {
                imported.failures.append(failure)
            } else if summary.assetIDs.count != pendingURLs.count {
                imported.failures.append("One or more files couldn't be copied into the project.")
            }
        }
        for asset in assets {
            let displayName = Self.disambiguatedMentionName(for: asset, existing: mentions)
            mentions.append(AgentMention(displayName: displayName, mediaRef: asset.id, type: asset.type))
        }
        imported.mentions = mentions
        return imported
    }

    /// Surface-owned generation sink; stale deliveries are discarded instead of entering agent chat.
    struct GenerationDialogIntentSink {
        let dialogID: String
        let handle: @MainActor (String) -> Void
    }
    var onGenerationDialogIntent: GenerationDialogIntentSink?

    struct DialogResponse: Equatable {
        let agentText: String
        let presentation: AgentUserPresentation
    }

    /// Builds separate model semantics and user-facing dialog presentation.
    static func dialogResponse(
        from dialog: AgentDialog,
        result: AgentDialogResult,
        attached: [AgentMention] = [],
        presentedAttachmentNames: [String]? = nil,
        userNotice: String? = nil,
        phase: String? = nil
    ) -> DialogResponse {
        var selections: [AgentChoiceRecord.Selection] = []
        var agentLines = ["The user submitted the \(dialog.title) dialog."]
        for section in dialog.sections {
            var semanticValues = result.labels(section.id)
            var presentedValues = semanticValues.map { section.transcriptValue(for: $0) }
            var selectedMediaDetails: [String] = []
            if let options = section.kind.options {
                let selectedIDs = result.selectedOptionIDs[section.id] ?? []
                let selectedOptions = options.filter { selectedIDs.contains($0.id) }
                let mediaValues = selectedOptions.compactMap { option -> String? in
                    guard option.mediaRef != nil,
                          let filename = result.selectedMediaFilenames[section.id]?[option.id]
                    else { return nil }
                    return "\(option.shortLabel) · \(filename)"
                }
                if !mediaValues.isEmpty { presentedValues = mediaValues }
                selectedMediaDetails = selectedOptions.compactMap { option in
                    guard let mediaRef = option.mediaRef else { return nil }
                    let filename = result.selectedMediaFilenames[section.id]?[option.id]
                    return [option.label, "mediaRef: \(mediaRef)", filename]
                        .compactMap { $0 }
                        .joined(separator: " · ")
                }
            }
            if let custom = result.customValues[section.id]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !custom.isEmpty {
                semanticValues.append(custom)
            }
            if case .toggle = section.kind {
                semanticValues = [(result.toggles[section.id] ?? false) ? "Yes" : "No"]
                presentedValues = semanticValues
            }
            if !semanticValues.isEmpty {
                selections.append(.init(label: section.shortLabel, values: presentedValues,
                    questionKey: section.id,
                    subject: dialog.modelChoice?.task.rawValue ?? dialog.workflowDecision?.rawValue ?? "dialog:\(dialog.id)",
                    userText: result.customValues[section.id]))
                agentLines.append("\(section.label): \(semanticValues.joined(separator: ", "))")
                if !selectedMediaDetails.isEmpty {
                    agentLines.append("Selected image assets: \(selectedMediaDetails.joined(separator: "; "))")
                }
            }
        }
        let direction = result.direction.trimmingCharacters(in: .whitespacesAndNewlines)
        if !direction.isEmpty { agentLines.append("Direction: \(direction)") }
        // One written answer is the user's own message; several stay with their questions.
        let written = dialog.sections.compactMap { section -> String? in
            guard case .text = section.kind,
                  let text = result.customValues[section.id]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return nil }
            return text
        }
        let typedText = !direction.isEmpty ? direction : written.count == 1 ? written.first : nil
        let attachmentNames = presentedAttachmentNames ?? (attached.isEmpty
            ? result.fileURLs.map {
                MediaFilename.display(
                    originalFilename: nil,
                    name: "",
                    storageURL: $0
                )
            }
            : attached.map(\.displayName))
        if !attachmentNames.isEmpty {
            let values = attached.isEmpty
                ? attachmentNames.joined(separator: ", ")
                : attached.map { "@\($0.displayName)" }.joined(separator: " ")
            agentLines.append("Attached \(attachmentNames.count == 1 ? "file" : "files"): \(values)")
        }
        if let question = dialog.generatedImageQuestion {
            let selected = result.selectedOptionIDs[GeneratedImageQuestion.selectionKey] ?? []
            let names = question.outputs.filter { selected.contains($0.id) }.map { $0.image.title }
            selections.append(.init(label: "Generated images", values: names.isEmpty
                ? ["Keep all \(question.outputs.count)"] : ["Regenerate: " + names.joined(separator: ", ")]))
        }
        let confirmed = selections.isEmpty && attachmentNames.isEmpty && result.fileURLs.isEmpty
        if !direction.isEmpty, dialog.textField != nil {
            selections.append(.init(label: dialog.title, values: [], questionKey: "text",
                subject: dialog.workflowDecision?.rawValue ?? "dialog:\(dialog.id)", userText: direction))
        }
        let needsRecord = !selections.isEmpty || !attachmentNames.isEmpty || confirmed
        var record = needsRecord ? AgentChoiceRecord(
            selections: selections,
            attachmentNames: attachmentNames,
            confirmed: confirmed,
            dialogTitle: dialog.title,
            phase: phase,
            scope: dialog.modelChoice == nil ? nil : (result.selectedOptionIDs[ProjectModelChoicePlan.scopeSection]?
                .contains(ProjectModelChoicePlan.Scope.thisTime.rawValue) == true ? "oneOff" : "project")
        ) : nil
        if let question = dialog.generatedImageQuestion {
            record?.generatedImageDecision = .init(batchID: question.batchID,
                kept: question.outputs.filter { !(result.selectedOptionIDs[GeneratedImageQuestion.selectionKey] ?? []).contains($0.id) }.map(\.id),
                regenerate: (result.selectedOptionIDs[GeneratedImageQuestion.selectionKey] ?? []).sorted())
        }
        return DialogResponse(
            agentText: agentLines.joined(separator: "\n"),
            presentation: AgentUserPresentation(
                choiceRecord: record,
                typedText: typedText,
                notice: userNotice
            )
        )
    }

    private func sendDialogResponse(
        _ dialog: AgentDialog,
        result: AgentDialogResult,
        attached: [AgentMention] = [],
        presentedAttachmentNames: [String]? = nil,
        userNotice: String? = nil,
        agentContext: String? = nil
    ) {
        var resolvedAttachmentNames = presentedAttachmentNames
        if resolvedAttachmentNames == nil, attached.isEmpty {
            resolvedAttachmentNames = result.fileURLs.map { userFacingFilename(for: $0) }
        }
        if dialog.purpose == .workflowIntake {
            completeWorkflowIntake(
                dialog,
                result: result,
                presentedAttachmentNames: resolvedAttachmentNames ?? [],
                didProvideMaterial: Self.didProvideWorkflowMaterial(result)
            )
            return
        }
        let response = Self.dialogResponse(
            from: dialog,
            result: result,
            attached: attached,
            presentedAttachmentNames: resolvedAttachmentNames,
            userNotice: userNotice,
            phase: dialogActivities[dialog.id]?.phase ?? currentTaskPhase ?? editor?.projectState?.nextPhaseName
        )
        let imageContext = dialog.generatedImageQuestion.map {
            $0.answerContext(selected: result.selectedOptionIDs[GeneratedImageQuestion.selectionKey] ?? [])
        }
        let text = [response.agentText, agentContext, imageContext].compactMap { value in
            guard let value, !value.isEmpty else { return nil }
            return value
        }.joined(separator: "\n\nHost result: ")
        let origin = dialogOrigins.removeValue(forKey: dialog.id) ?? .direct
        var activity = dialogActivities.removeValue(forKey: dialog.id)
            ?? (restoredWithoutTask == dialog.id ? taskOfSavedQuestion(dialog) : nil)
        if dialog.purpose == .mediaOrganization { activity?.mediaOrganizationFinished = true }
        if dialog.purpose == .captionRevision { activity?.captionRevisionFinished = true }
        sendDialogTurn(
            text: text,
            mentions: attached,
            presentation: response.presentation,
            origin: origin,
            taskActivity: activity
        )
    }

    private func sendDialogTurn(
        text: String,
        mentions: [AgentMention],
        hidden: Bool = false,
        presentation: AgentUserPresentation? = nil,
        origin: ToolCallOrigin,
        taskActivity: AgentTurnActivity?
    ) {
        switch origin {
        case .externalMCP:
            return
        case .inAppChat(let sessionID),
             .embeddedRuntime(let sessionID, _):
            guard sessions.contains(where: { $0.id == sessionID }) else { return }
            if currentSessionId != sessionID {
                selectSession(sessionID)
            }
            prepareToolCallsForFollowUp(from: origin)
        case .direct:
            break
        }
        send(
            text: text,
            mentions: mentions,
            hidden: hidden,
            presentation: presentation,
            taskActivity: continuingTaskActivity(taskActivity)
        )
    }

    private func sendDialogFailure(
        _ dialog: AgentDialog,
        result: AgentDialogResult,
        notice: String,
        agentContext: String? = nil
    ) {
        if dialog.purpose == .workflowIntake {
            submittingDialogID = nil
            dialogSubmissionError = notice
            return
        }
        sendDialogResponse(
            dialog,
            result: result,
            presentedAttachmentNames: [],
            userNotice: notice,
            agentContext: agentContext ?? "The host couldn't complete the requested file attachment."
        )
    }

    nonisolated private static func didProvideWorkflowMaterial(
        _ result: AgentDialogResult
    ) -> Bool {
        !result.fileURLs.isEmpty
            || !result.direction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func completeWorkflowIntake(
        _ dialog: AgentDialog,
        result: AgentDialogResult?,
        presentedAttachmentNames: [String] = [],
        didProvideMaterial: Bool
    ) {
        guard pendingDialog?.id == dialog.id else { return }
        let preservedIntakeKey = activeIntakeDraftKey
        let preservedDraft = dialogDraft
        let preservedSelections = dialogChoiceSelections
        submittingDialogID = nil
        pendingDialog = nil
        guard let editor else {
            activeIntakeDraftKey = preservedIntakeKey
            pendingDialog = dialog
            dialogDraft = preservedDraft
            dialogChoiceSelections = preservedSelections
            dialogSubmissionError = "The project is unavailable. Reopen it and try again."
            return
        }
        let phase = editor.pipelineAgentHarness.workflowIntakePhase(
            dialogID: dialog.id
        )
        let reconciliation = editor.pipelineAgentHarness.resolveWorkflowIntake(
            dialogID: dialog.id,
            didProvideMaterial: didProvideMaterial,
            editor: editor
        )
        if let failure = reconciliation.failure {
            activeIntakeDraftKey = preservedIntakeKey
            pendingDialog = dialog
            dialogDraft = preservedDraft
            dialogChoiceSelections = preservedSelections
            dialogSubmissionError = failure
            return
        }
        appendWorkflowRecord(
            dialog: dialog,
            result: result,
            attachmentNames: presentedAttachmentNames,
            phase: phase,
            didProvideMaterial: didProvideMaterial
        )
        if let origin = dialogOrigins.removeValue(forKey: dialog.id) {
            prepareToolCallsForFollowUp(from: origin)
        }
        Task { @MainActor [weak self] in
            await self?.editor?.refreshEngineState()
        }
    }

    private func appendWorkflowRecord(
        dialog: AgentDialog,
        result: AgentDialogResult?,
        attachmentNames: [String],
        phase: String?,
        didProvideMaterial: Bool
    ) {
        let direction = result?.direction.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let detail: String?
        if dialog.fileIntake?.namePrompt != nil, !direction.isEmpty {
            detail = direction
        } else if didProvideMaterial, attachmentNames.isEmpty {
            detail = "Text provided"
        } else {
            detail = nil
        }
        let outcome: AgentWorkflowRecord.Outcome
        if didProvideMaterial {
            outcome = attachmentNames.isEmpty ? .provided : .attached
        } else if dialog.fileIntake?.completionLabel?.lowercased() == "done" {
            outcome = .completed
        } else {
            outcome = .skipped
        }
        let message = AgentMessage(
            role: .user,
            blocks: [],
            userPresentation: AgentUserPresentation(
                choiceRecord: nil,
                typedText: nil,
                workflowRecord: AgentWorkflowRecord(
                    title: dialog.title,
                    symbol: dialog.symbol,
                    phase: phase,
                    detail: detail,
                    attachmentNames: attachmentNames,
                    outcome: outcome,
                    decisionContextVersion: 1
                )
            )
        )
        messages.append(message)
        checkpointCurrentSession()
    }

    func recordHostState(
        _ record: AgentHostStateRecord,
        origin: ToolCallOrigin,
        toolUseID: String? = nil,
        turnReference: AgentHostTurnReference? = nil
    ) {
        guard let sessionID = origin.chatSessionID else { return }
        let verifiedTurnReference = verifiedHostTurnReference(
            turnReference,
            origin: origin
        )
        if turnReference != nil, verifiedTurnReference == nil {
            Log.agent.notice(
                "discarded host state with a stale turn reference id=\(record.id.uuidString)"
            )
            return
        }
        if sessionID == currentSessionId {
            guard Self.attachHostState(
                record,
                toolUseID: toolUseID,
                turnReference: verifiedTurnReference,
                to: &messages
            ) else { return }
            syncMessagesIntoCurrentSession()
            onSessionsChanged?()
            return
        }
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else {
            return
        }
        guard Self.attachHostState(
            record,
            toolUseID: toolUseID,
            turnReference: verifiedTurnReference,
            to: &sessions[index].messages
        ) else { return }
        sessions[index].updatedAt = Date()
        onSessionsChanged?()
    }

    func captureHostTurnReference(
        origin: ToolCallOrigin
    ) -> AgentHostTurnReference? {
        let chatSessionID: UUID
        let generationID: UUID
        switch origin {
        case .embeddedRuntime(let sessionID, let runtimeGenerationID):
            chatSessionID = sessionID
            generationID = runtimeGenerationID
        case .inAppChat(let sessionID):
            guard let runtimeGenerationID else { return nil }
            chatSessionID = sessionID
            generationID = runtimeGenerationID
        case .direct, .externalMCP:
            return nil
        }
        guard
            let reference = hostTurnReferences[generationID],
            reference.projectGenerationID == projectGenerationID,
            reference.chatSessionID == chatSessionID,
            reference.runtimeGenerationID == generationID,
            sessionContainsMessage(
                reference.inputMessageID,
                sessionID: chatSessionID
            ) else { return nil }
        return reference
    }

    func reviewModelEvidence(origin: ToolCallOrigin, toolUseID: String, expectedTool: ToolName,
                             arguments: [String: Any]) async throws -> HostAgentReviewEvidence {
        guard !Task.isCancelled, let turn = captureHostTurnReference(origin: origin),
              currentSessionId == turn.chatSessionID, runtimeGenerationID == turn.runtimeGenerationID,
              let adapter = runtimeAdapter,
              adapter.state == .running(sessionID: turn.chatSessionID, turnID: turn.logicalTurnID) else {
            throw ToolError("The review response has no active originating host turn.")
        }
        let response = await adapter.awaitModelResponseEvidence(toolUseID: toolUseID,
            sessionID: turn.chatSessionID, turnID: turn.logicalTurnID)
        guard !Task.isCancelled, runtimeAdapter === adapter,
              currentSessionId == turn.chatSessionID, runtimeGenerationID == turn.runtimeGenerationID,
              captureHostTurnReference(origin: origin) == turn,
              adapter.state == .running(sessionID: turn.chatSessionID, turnID: turn.logicalTurnID),
              let response else {
            throw ToolError("The review response has no verified model in its active host turn. Run the review again.")
        }
        try response.requireHostCall(tool: expectedTool.rawValue, origin: origin, turn: turn,
            toolUseID: toolUseID, arguments: arguments)
        return HostAgentReviewEvidence(projectGenerationID: turn.projectGenerationID,
            chatSessionID: turn.chatSessionID, runtimeGenerationID: turn.runtimeGenerationID,
            logicalTurnID: turn.logicalTurnID, inputMessageID: turn.inputMessageID, response: response)
    }

    func requireCurrentReviewEvidence(_ evidence: HostAgentReviewEvidence) throws {
        let origin = ToolCallOrigin.embeddedRuntime(chatSessionID: evidence.chatSessionID,
            runtimeGenerationID: evidence.runtimeGenerationID)
        let expected = AgentHostTurnReference(projectGenerationID: evidence.projectGenerationID,
            chatSessionID: evidence.chatSessionID, runtimeGenerationID: evidence.runtimeGenerationID,
            logicalTurnID: evidence.logicalTurnID, inputMessageID: evidence.inputMessageID)
        guard !Task.isCancelled, currentSessionId == evidence.chatSessionID,
              runtimeGenerationID == evidence.runtimeGenerationID,
              captureHostTurnReference(origin: origin) == expected,
              runtimeAdapter?.state == .running(sessionID: evidence.chatSessionID, turnID: evidence.logicalTurnID),
              runtimeAdapter?.modelResponseEvidence(toolUseID: evidence.response.toolUseID) == evidence.response else {
            throw ToolError("The model review's originating host turn changed. Run the review again.")
        }
    }

    private func verifiedHostTurnReference(
        _ reference: AgentHostTurnReference?,
        origin: ToolCallOrigin
    ) -> AgentHostTurnReference? {
        guard let reference,
              reference.projectGenerationID == projectGenerationID,
              reference.chatSessionID == origin.chatSessionID,
              sessionContainsMessage(
                  reference.inputMessageID,
                  sessionID: reference.chatSessionID
              ) else { return nil }
        switch origin {
        case .embeddedRuntime(let sessionID, let runtimeGenerationID):
            return sessionID == reference.chatSessionID
                    && runtimeGenerationID == reference.runtimeGenerationID
                ? reference
                : nil
        case .inAppChat(let sessionID):
            return sessionID == reference.chatSessionID ? reference : nil
        case .direct, .externalMCP:
            return nil
        }
    }

    private func sessionContainsMessage(
        _ messageID: UUID,
        sessionID: UUID
    ) -> Bool {
        if currentSessionId == sessionID {
            return messages.contains { $0.id == messageID }
        }
        return sessions.first(where: { $0.id == sessionID })?.messages.contains {
            $0.id == messageID
        } == true
    }

    @discardableResult
    private static func attachHostState(
        _ record: AgentHostStateRecord,
        toolUseID: String?,
        turnReference: AgentHostTurnReference?,
        to messages: inout [AgentMessage]
    ) -> Bool {
        let searchableIndices: [Int]
        if let turnReference {
            guard let anchor = messages.firstIndex(where: {
                $0.id == turnReference.inputMessageID && $0.role == .user
            }) else { return false }
            let end = messages.indices.dropFirst(anchor + 1).first(where: {
                messages[$0].role == .user && messages[$0].blocks.contains {
                    if case .text = $0 { return true }
                    return false
                }
            }) ?? messages.endIndex
            searchableIndices = Array(anchor..<end)
        } else {
            searchableIndices = Array(messages.indices)
        }
        if let messageIndex = searchableIndices.reversed().first(where: { index in
            messages[index].hostStateRecords.contains { $0.id == record.id }
        }), let stateIndex = messages[messageIndex].hostStateRecords.firstIndex(where: {
            $0.id == record.id
        }) {
            let prior = messages[messageIndex].hostStateRecords[stateIndex]
            messages[messageIndex].hostStateRecords[stateIndex] = record.associated(
                with: toolUseID ?? prior.toolUseID,
                retaining: prior.id
            )
            return true
        }
        let requestedID = toolUseID ?? record.toolUseID
        if let requestedID,
           let messageIndex = searchableIndices.first(where: { index in
               messages[index].role == .assistant
                   && messages[index].blocks.contains {
                       if case .toolUse(let id, _, _) = $0 {
                           return id == requestedID
                       }
                       return false
                   }
           }) {
            let associated = record.associated(with: requestedID)
            if let index = messages[messageIndex].hostStateRecords.firstIndex(where: {
                $0.toolUseID == requestedID && $0.phase == associated.phase
            }) {
                let priorID = messages[messageIndex].hostStateRecords[index].id
                messages[messageIndex].hostStateRecords[index] = associated.associated(
                    with: requestedID,
                    retaining: priorID
                )
            } else {
                messages[messageIndex].hostStateRecords.append(associated)
            }
            return true
        }
        guard let turnReference,
              let messageIndex = messages.firstIndex(where: {
                  $0.id == turnReference.inputMessageID && $0.role == .user
              }) else { return false }
        messages[messageIndex].hostStateRecords.append(
            record.associated(with: requestedID)
        )
        return true
    }

    /// The compact intent line for a generation dialog — picked chip labels then the free-text
    /// direction, comma-joined (matches the music tab's original composition).
    private static func intentLine(from dialog: AgentDialog, result: AgentDialogResult) -> String {
        var parts: [String] = []
        for section in dialog.sections {
            if let options = section.kind.options, let ids = result.selectedOptionIDs[section.id] {
                parts += options.filter { ids.contains($0.id) }.map(\.label)
            } else { parts += result.labels(section.id) }
            if let custom = result.customValues[section.id]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                parts.append(custom)
            }
        }
        if !result.direction.isEmpty { parts.append(result.direction) }
        return parts.joined(separator: ", ")
    }

    /// Dismissing a dialog must not leave the agent waiting forever (it STOP-and-waits after show_dialog).
    /// A dismissed chat-clarification dialog tells the agent it was skipped so it can move on.
    func cancelDialog() {
        let dialog = pendingDialog
        if let dialog, dialog.purpose == .workflowIntake {
            guard dialog.fileIntake?.required != true, submittingDialogID == nil else { return }
            completeWorkflowIntake(dialog, result: nil, didProvideMaterial: false)
            return
        }
        let origin = dialog.flatMap { dialogOrigins.removeValue(forKey: $0.id) } ?? .direct
        var activity = dialog.flatMap { dialogActivities.removeValue(forKey: $0.id) }
        if dialog?.purpose == .mediaOrganization { activity?.mediaOrganizationFinished = true }
        if dialog?.purpose == .captionRevision { activity?.captionRevisionFinished = true }
        let withheld = withheldImages
        dialogSubmissionError = nil
        pendingDialog = nil
        if dialog?.purpose == .captionRevision, origin == .direct { return }
        if let dialog, [.chatClarification, .mediaOrganization, .captionRevision, .modelChoice, .storyDecision].contains(dialog.purpose) {
            sendDialogTurn(
                text: withheld.map { images in images.request.map { images.dialog.lookHandover($0) } ?? images.dialog.dismissalMessage }
                    ?? editor.flatMap { $0.pipelineAgentHarness.treatmentDismissal(dialog, editor: $0) } ?? dialog.dismissalMessage,
                mentions: [],
                hidden: true,
                origin: origin,
                taskActivity: activity
            )
        }
    }

    /// A card owns the composer dock — a pending dialog, a spend approval, or a gate approval — so the
    /// input can't send. UI reads this to disable Send AND to hide the selection scope chip, which acts
    /// only on a targeted instruction the user can't dispatch until the card is answered.
    var isComposerBlocked: Bool { composerBlocker != nil }

    enum ComposerBlocker: Equatable {
        case dialog, repairPause, spendApproval, generationBatch, gateApproval, storyChoice, hostFollowUp

        var reason: String {
            switch self {
            case .dialog: "Answer the open question before starting a task."
            case .repairPause: "Resolve the paused repair before starting a task."
            case .spendApproval, .generationBatch: "Resolve the generation decision before starting a task."
            case .gateApproval: "Resolve the phase decision before starting a task."
            case .storyChoice: "Choose the story material in the Brief before starting a task."
            case .hostFollowUp: "Your answer is being handed to the AI."
            }
        }
    }

    var composerBlocker: ComposerBlocker? {
        if pendingDialog != nil { return .dialog }
        if currentPipelineRepairFailure != nil { return .repairPause }
        if pendingSpendApproval != nil { return .spendApproval }
        if editor?.generationBatchCoordinator.pending != nil { return .generationBatch }
        if pendingGateApproval != nil { return .gateApproval }
        if awaitsStoryChoice { return .storyChoice }
        if hasPendingHostFollowUp { return .hostFollowUp }
        return nil
    }

    // MARK: - Spend approval (Cost-Guard, M7)

    /// The ONE pending spend confirmation (locked provider architecture — user has the final word on
    /// paid agent renders). Set while an agent render waits for approval; the composer dock renders a
    /// `SpendApprovalCard` above the input, exactly where the generative dialog lives (never a modal).
    private(set) var pendingSpendApproval: SpendApproval? {
        didSet {
            captureDiagnosticTranscript()
            trackDecisionWait("spend", sessionID: pendingSpendApproval == nil ? nil : pendingSpendOperation?.origin.chatSessionID)
        }
    }
    private(set) var spendApprovalError: String?
    /// The pipeline phase the pending paid run belongs to; the card offers to approve that whole phase.
    private(set) var pendingSpendPhase: String?
    private(set) var pendingSpendIsStoryboardSketch = false
    /// The phase whose page shows the pending paid run's result.
    var pendingSpendResultPhase: String? {
        GenerationResultSurface.phase(requestPhase: pendingSpendPhase, storyboardSketch: pendingSpendIsStoryboardSketch)
    }
    /// Set while a run starts under the user's phase approval, so the dock shows no card.
    private(set) var autoApprovingSpendPhase: String?
    private(set) var runningSpendStatus: SpendRunStatus? {
        didSet {
            guard oldValue?.runToken != runningSpendStatus?.runToken else { return }
            if let old = oldValue {
                addWorkTime(Date().timeIntervalSince(old.startedAt), to: .provider, sessionID: old.chatSessionID)
            }
        }
    }

    var spendApprovalIsRunning: Bool { runningSpendStatus != nil }

    var currentSpendRun: SpendRunStatus? {
        guard let status = runningSpendStatus,
              status.chatSessionID == nil || status.chatSessionID == currentSessionId else {
            return nil
        }
        return status
    }

    @ObservationIgnored
    private var pendingSpendOperation: PendingSpendOperation?

    @ObservationIgnored
    private var spendApprovalRefresh: (@MainActor () -> SpendApproval)?

    @ObservationIgnored
    private var spendPreparationTask: Task<Void, Never>?

    @ObservationIgnored
    private var spendPreparationID: UUID?

    @ObservationIgnored
    private var generationBatchOrigins: [String: (origin: ToolCallOrigin, marker: String, activity: AgentTurnActivity?)] = [:]

    func presentGenerationBatch(
        _ batch: GenerationBatch,
        recoveries: [String: GenerationBatchRecovery],
        origin: ToolCallOrigin,
        editor: EditorViewModel
    ) throws -> ToolResult {
        if case .externalMCP = origin { throw ToolError("Start batch approval from an in-app chat.") }
        guard !isComposerBlocked, editor.generationBatchCoordinator.pending == nil else {
            throw ToolError("Finish the current native decision before reviewing a generation batch.")
        }
        let unpriced = batch.payload.items.filter { $0.package.payload.estimate == nil }.count
        let marker = unpriced == 0
            ? "Generation batch \(batch.id) is waiting for native approval and completion."
            : "Generation batch \(batch.id) is waiting for native approval and completion. "
                + "\(unpriced) of \(batch.payload.items.count) items have no cost estimate; the user can retry pricing "
                + "or explicitly approve this exact batch without an estimate. Do not describe it as priced or as waiting only for approval."
        generationBatchOrigins[batch.id] = (origin, marker, taskActivity(from: origin))
        workIntervals.begin("batch-wait:\(batch.id)", sessionID: origin.chatSessionID, category: .waiting)
        editor.agentPanelVisible = true
        do { try editor.generationBatchCoordinator.present(batch, recoveries: recoveries) }
        catch {
            generationBatchOrigins.removeValue(forKey: batch.id)
            _ = workIntervals.end("batch-wait:\(batch.id)")
            throw error
        }

        suspendToolCalls(from: origin)
        if !recoveries.values.contains(where: \.requiresConfirmation),
           let phase = batch.payload.phase, let grant = editor.phaseSpendApproval.active(phase: phase, editor: editor) {
            editor.generationBatchCoordinator.approveUnderPhaseApproval(editor: editor, expectedBatchID: batch.id, grant: grant)
        }
        return .suspended(marker)
    }

    func replaceGenerationBatchPresentation(oldID: String, newID: String) {
        if let origin = generationBatchOrigins.removeValue(forKey: oldID) { generationBatchOrigins[newID] = origin }
        if let jobs = oneTimeBatchJobs.removeValue(forKey: oldID) { oneTimeBatchJobs[newID] = jobs }
        workIntervals.rekey("batch-wait:\(oldID)", to: "batch-wait:\(newID)")
    }

    func noteGenerationBatchStarted(_ batchID: String) {
        closeWorkInterval("batch-wait:\(batchID)")
        workIntervals.begin("batch-run:\(batchID)", sessionID: generationBatchOrigins[batchID]?.origin.chatSessionID,
            category: .provider)
    }

    /// Whether an existing chat still waits for this batch.
    func awaitsGenerationBatch(_ batchID: String) -> Bool {
        guard let sessionID = generationBatchOrigins[batchID]?.origin.chatSessionID else { return false }
        return sessions.contains { $0.id == sessionID }
    }

    private func forgetGenerationBatchOrigins(of sessionID: UUID) {
        for (batchID, stored) in generationBatchOrigins where stored.origin.chatSessionID == sessionID {
            generationBatchOrigins.removeValue(forKey: batchID)
            _ = workIntervals.end("batch-wait:\(batchID)")
            _ = workIntervals.end("batch-run:\(batchID)")
            resumeToolCalls(from: stored.origin)
        }
    }

    /// The chat stops describing an approved batch as waiting for approval.
    func noteGenerationBatchPaused(_ batchID: String) {
        guard let note = pausedBatchNote(batchID) else { return }
        closeWorkInterval("batch-run:\(batchID)")
        trackDecisionWait("batch-wait:\(batchID)", sessionID: generationBatchOrigins[batchID]?.origin.chatSessionID)
        replaceGenerationBatchMarker(batchID, with: note)
    }

    func noteGenerationBatchContinued(_ batchID: String) {
        noteGenerationBatchStarted(batchID)
        replaceGenerationBatchMarker(batchID, with: "Generation batch \(batchID) is approved and running. Wait for its host result.")
    }

    private func replaceGenerationBatchMarker(_ batchID: String, with text: String) {
        guard let stored = generationBatchOrigins[batchID],
              replacePendingSpendToolResult(.ok(text), origin: stored.origin, marker: stored.marker) else { return }
        generationBatchOrigins[batchID]?.marker = text
    }

    /// What the agent has to know about a paused batch: its reason, who decides, and where.
    func pausedBatchNote(_ batchID: String) -> String? {
        guard let pause = editor?.generationBatchCoordinator.pausedBatches[batchID] else { return nil }
        let decision = pause.needsNewRequests
            ? "Continuing cannot succeed. The user chooses Prepare again, and the host then asks you for a new batch."
            : "The user chooses Continue approved requests or Cancel remaining requests."
        return "Generation batch \(batchID) is approved but paused; its next request was not sent. Reason: \(pause.reasonSentence) \(decision) "
            + "The decision is open in Production, below the current phase, and in AI activity under Generation batches. "
            + "Until then only get_generation_batches and get_project_state are available here. If the user asks, name this reason and this decision. "
            + "Do not prepare or generate these items again, and do not suggest a new chat or a restart."
    }

    /// The batch settled or was declined. Its completed items end the one-time choices their jobs reserved; an item
    /// whose provider job can still finish keeps its reservation; every other item releases it.
    func completeGenerationBatch(_ batchID: String, message: String, completedItemIDs: Set<String> = [],
                                 openItemIDs: Set<String> = []) {
        var open: [String: UUID] = [:]
        for (itemID, job) in oneTimeBatchJobs.removeValue(forKey: batchID) ?? [:] {
            if openItemIDs.contains(itemID) { open[itemID] = job; continue }
            finishOneTimeModelJob(job, succeeded: completedItemIDs.contains(itemID))
        }
        if !open.isEmpty { oneTimeBatchJobs[batchID] = open }
        closeWorkInterval("batch-wait:\(batchID)")
        closeWorkInterval("batch-run:\(batchID)")
        guard let stored = generationBatchOrigins.removeValue(forKey: batchID) else { return }
        let result = ToolResult.ok(message)
        replacePendingSpendToolResult(result, origin: stored.origin, marker: stored.marker)
        enqueueSpendFollowUp(message, origin: stored.origin, result: result, taskActivity: stored.activity)
    }

    @ObservationIgnored
    private var pendingSpendFollowUps: [SpendFollowUp] = []

    @ObservationIgnored
    private var runningSpendTask: Task<Void, Never>?

    @ObservationIgnored
    private var runningSpendCancel: (@MainActor () -> Void)?

    @ObservationIgnored
    private var hostFollowUpStartInProgress = false

    private struct PendingSpendOperation {
        let origin: ToolCallOrigin
        let taskActivity: AgentTurnActivity?
        let acquirePipelineMutation: @MainActor () throws -> SpendPipelineMutationLease?
        let prepare: (@MainActor (SpendOption) async throws -> GenerationPackageV1)?
        let execute: @MainActor (SpendOption) async throws -> ToolResult
        let cancel: @MainActor () -> Void
    }

    struct SpendRunStatus: Equatable, Sendable {
        let id: String
        let chatSessionID: UUID?
        let actionLabel: String
        let modelName: String
        let providerName: String
        var cancellationRequested: Bool
        var startedAt: Date = Date()
        var providerConfirmedAt: Date?
        var runToken = UUID()
    }

    private struct SpendFollowUp {
        let origin: ToolCallOrigin
        let taskActivity: AgentTurnActivity?
        let text: String
        let imageBlocks: [[String: Any]]
    }

    private var currentSpendFollowUp: SpendFollowUp? {
        guard let currentSessionId else { return nil }
        return pendingSpendFollowUps.first {
            $0.origin.chatSessionID == currentSessionId
        }
    }

    private static let spendSuspensionText =
        "The spend approval card is open. End this turn and wait for the host result; do not retry this tool call."

    /// Register the exact operation behind the approval and end the current agent turn immediately.
    /// Human wait time never holds an MCP request open: the card starts the stored operation in a
    /// fresh host task, then reports its result to the originating chat as a semantic follow-up.
    func requestSpendApproval(
        _ approval: SpendApproval,
        origin: ToolCallOrigin,
        editor: EditorViewModel,
        pipelineScope: SpendPipelineScope? = nil,
        storyboardSketch: Bool = false,
        refresh: (@MainActor () -> SpendApproval)? = nil,
        cancel: @escaping @MainActor (EditorViewModel) -> Void = { _ in },
        prepare: (@MainActor (EditorViewModel, SpendOption) async throws -> GenerationPackageV1)? = nil,
        execute: @escaping @MainActor (EditorViewModel, SpendOption) async throws -> ToolResult
    ) throws -> ToolResult {
        guard (approval.requiresGenerationPackage == true) == (prepare != nil) else {
            throw ToolError("The spend card and request preparer do not share the same approval contract.")
        }
        if case .externalMCP = origin {
            throw ToolError(
                "External MCP sessions cannot own an in-app spend approval. Start the request from an in-app chat."
            )
        }
        guard pendingDialog == nil else {
            throw ToolError("A host-owned dialog is already waiting for the user.")
        }
        guard nativeGateMutationID == nil else {
            throw ToolError("A native pipeline gate change is already being applied.")
        }
        guard pendingGateApproval == nil else {
            throw ToolError("A gate approval is already waiting for the user.")
        }
        guard pendingSpendOperation == nil, pendingSpendApproval == nil,
              editor.generationBatchCoordinator.pending == nil else {
            throw ToolError("A spend approval is already waiting for the user.")
        }
        guard runningSpendTask == nil else {
            throw ToolError(
                "An approved generation is already running. Wait for it to finish or cancel it before starting another paid request."
            )
        }
        if pipelineScope == nil,
           let workingRoot = editor.workingRoot,
           DataRootResolver.dataRoot(of: workingRoot) != nil {
            throw ToolError(
                "The paid pipeline operation has no project execution scope. Start it again from its generation tool."
            )
        }
        editor.agentPanelVisible = true
        spendApprovalError = nil
        spendApprovalRefresh = refresh
        let acquirePipelineMutation: @MainActor () throws -> SpendPipelineMutationLease? = {
            [weak editor] in
            guard let pipelineScope else { return nil }
            guard let editor else {
                throw ToolError(
                    "The project closed before the approved operation could start."
                )
            }
            return try pipelineScope.acquireMutation(editor: editor, label: approval.actionLabel)
        }
        let prepareOperation: (@MainActor (SpendOption) async throws -> GenerationPackageV1)?
        if let prepare {
            prepareOperation = { [weak editor] option in
                guard let editor else {
                    throw ToolError("The project closed before request preparation.")
                }
                return try await prepare(editor, option)
            }
        } else {
            prepareOperation = nil
        }
        let executeOperation: @MainActor (SpendOption) async throws -> ToolResult = {
            [weak editor] option in
            guard let editor else {
                throw ToolError(
                    "The project closed before the approved operation could start."
                )
            }
            return try await execute(editor, option)
        }
        let cancelOperation: @MainActor () -> Void = { [weak editor] in
            guard let editor else { return }
            cancel(editor)
        }
        pendingSpendOperation = PendingSpendOperation(
            origin: origin,
            taskActivity: taskActivity(from: origin),
            acquirePipelineMutation: acquirePipelineMutation,
            prepare: prepareOperation,
            execute: executeOperation,
            cancel: cancelOperation
        )
        suspendToolCalls(from: origin)
        pendingSpendPhase = pipelineScope?.phase
        pendingSpendIsStoryboardSketch = storyboardSketch
        pendingSpendApproval = SpendSelectionPreferences.applyingStoredSelection(
            to: approval
        )
        if let phase = pipelineScope?.phase,
           let grant = editor.phaseSpendApproval.active(phase: phase, editor: editor),
           approval.modelRequirement?.unavailableReason == nil, !approval.requiresConfirmation,
           let option = approval.options.first(where: { $0.id == approval.recommendedOptionId }) {
            startPhaseApprovedSpend(option: option, grant: grant, editor: editor)
        }
        return .suspended(Self.spendSuspensionText)
    }

    /// Runs the pending request with the resolver's default route under the user's phase approval,
    /// through the same preparation and approval path a click takes. Any failure shows the card.
    private func startPhaseApprovedSpend(option: SpendOption, grant: PhaseSpendApproval, editor: EditorViewModel) {
        guard let approvalID = pendingSpendApproval?.id else { return }
        let phase = grant.phase
        autoApprovingSpendPhase = phase
        Task { @MainActor [weak self, weak editor] in
            guard let self else { return }
            defer { if self.autoApprovingSpendPhase == phase { self.autoApprovingSpendPhase = nil } }
            try? await self.toolExecutor?.awaitModelIndex()
            guard let editor, self.pendingSpendApproval?.id == approvalID,
                  editor.phaseSpendApproval.isActive(grant, editor: editor) else { return }
            var selected = option
            if self.pendingSpendApproval?.requiresGenerationPackage == true {
                self.prepareSpendOption(option)
                _ = await self.spendPreparationTask?.value
                guard self.pendingSpendApproval?.id == approvalID,
                      let prepared = self.pendingSpendApproval?.options.first(where: { $0.id == option.id }),
                      prepared.generationPackage != nil else { return }
                selected = prepared
            }
            if let package = selected.generationPackage, await GenerationRetake.needUserDecision([(package, nil)], editor: editor) { return }
            // The grant may have ended, not cover an unknown price, or be older than a refusal; then the card decides.
            guard self.pendingSpendApproval?.id == approvalID,
                  PhaseSpendApprovalController.covers(grant, priceKnown: selected.generationPackage?.payload.estimate != nil),
                  editor.phaseSpendApproval.isActive(grant, editor: editor),
                  ProviderRefusalLog.permitsAutomaticStart(of: [selected.generationPackage?.refusalScope()
                      ?? .init(shotID: nil, sheetSubject: nil, requestSHA256: nil)],
                      approvedAt: grant.grantedAt, home: editor.workingRoot) else { return }
            await self.approveSpendRecordingPhaseRun(selected, approvalID: approvalID, editor: editor,
                recordSelection: false, approvedAt: grant.grantedAt, automatically: true)
        }
    }

    /// The user approves every paid agent run of the pending request's phase, starting with this one.
    func approveSpendForPhase(_ option: SpendOption) async {
        guard let editor, let phase = pendingSpendPhase, let approvalID = pendingSpendApproval?.id else { return }
        guard editor.phaseSpendApproval.grant(phase: phase, editor: editor,
            coversUnknownPrices: option.generationPackage?.payload.estimate == nil) != nil else {
            spendApprovalError = "This phase can't be approved as a whole right now. Approve this run on its own."
            return
        }
        await approveSpendRecordingPhaseRun(option, approvalID: approvalID, editor: editor, recordSelection: true)
    }

    private func approveSpendRecordingPhaseRun(
        _ option: SpendOption,
        approvalID: String,
        editor: EditorViewModel,
        recordSelection: Bool,
        approvedAt: Date = Date(),
        automatically: Bool = false
    ) async {
        let label = pendingSpendApproval?.actionLabel ?? option.modelName
        await approveSpend(option, recordSelection: recordSelection, approvedAt: approvedAt, automatically: automatically)
        guard runningSpendStatus?.id == approvalID else { return }
        editor.phaseSpendApproval.recordRun(id: approvalID, label: label,
            detail: "\(option.modelName) via \(option.providerLabel)",
            images: option.generationPackage?.imageCount, costEUR: option.generationPackage?.payload.estimate?.eurAmount,
            editor: editor)
    }

    func refreshSpendApproval() {
        guard let current = pendingSpendApproval,
              let refresh = spendApprovalRefresh else { return }
        let updated = SpendSelectionPreferences.applyingStoredSelection(
            to: refresh()
        )
        guard updated.id == current.id else { return }
        spendPreparationTask?.cancel()
        spendPreparationID = nil
        pendingSpendApproval = updated
    }

    func prepareSpendOption(_ option: SpendOption) {
        guard let approval = pendingSpendApproval, approval.requiresGenerationPackage == true,
              approval.options.contains(option), let operation = pendingSpendOperation,
              let prepare = operation.prepare else { return }
        let previous = spendPreparationTask
        previous?.cancel()
        let requestID = UUID()
        spendPreparationID = requestID
        spendApprovalError = nil
        pendingSpendApproval = approval.replacingOptions(approval.options.map { item in
            var value = item; value.generationPackage = nil; return value
        })
        spendPreparationTask = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, self.spendPreparationID == requestID,
                  self.pendingSpendApproval?.id == approval.id else { return }
            do {
                let lease = try operation.acquirePipelineMutation()
                defer {
                    if let lease { lease.coordinator.endMutation(projectRoot: lease.dataRoot, id: lease.id) }
                }
                let package = try await prepare(option)
                try package.validate()
                guard package.payload.target == option.target else { throw ToolError("The prepared package changed the selected provider or model.") }
                try Task.checkCancellation()
                guard self.spendPreparationID == requestID, let current = self.pendingSpendApproval,
                      current.id == approval.id, current.preparationRevision == approval.preparationRevision else { return }
                self.pendingSpendApproval = current.replacingOptions(current.options.map { item in
                    var value = item
                    value.generationPackage = value.id == option.id ? package : nil
                    return value
                })
            } catch {
                guard self.spendPreparationID == requestID else { return }
                self.spendApprovalError = error.localizedDescription
            }
        }
    }

    func approveSpend(_ option: SpendOption, recordSelection: Bool = true, approvedAt: Date = Date(),
                      automatically: Bool = false) async {
        guard runningSpendTask == nil else { return }
        guard let approval = pendingSpendApproval,
              approval.options.contains(option) else {
            spendApprovalError = "This provider and model are no longer part of the pending approval."
            return
        }
        do {
            guard try option.isAvailable(activation: .current(), in: editor) else {
                spendApprovalError = "This provider or model is no longer available. Choose another valid option."
                return
            }
        } catch {
            spendApprovalError = error.localizedDescription
            return
        }
        if approval.requiresGenerationPackage == true, option.generationPackage == nil {
            spendApprovalError = "Prepare and review this request before approving generation."
            return
        }
        guard let operation = pendingSpendOperation else {
            spendApprovalError = "The approved operation is no longer available. Decline it and try again."
            return
        }
        let pipelineLease: SpendPipelineMutationLease?
        do {
            pipelineLease = try operation.acquirePipelineMutation()
        } catch {
            spendApprovalError = error.localizedDescription
            return
        }
        if recordSelection { SpendSelectionPreferences.record(option, for: approval) }
        if let requirement = approval.modelRequirement {
            Log.generation.notice(
                "spend \(approval.id) confirmed option=\(option.id) recommended=\(approval.recommendedOptionId) "
                    + "required=\(requirement.modelId ?? "none") model_change=\(requirement.isModelChange(option))"
            )
        }
        spendPreparationID = nil
        spendPreparationTask = nil
        pendingSpendApproval = nil
        pendingSpendPhase = nil
        pendingSpendIsStoryboardSketch = false
        spendApprovalRefresh = nil
        pendingSpendOperation = nil
        spendApprovalError = nil
        runningSpendStatus = SpendRunStatus(
            id: approval.id,
            chatSessionID: operation.origin.chatSessionID,
            actionLabel: approval.actionLabel,
            modelName: option.modelName,
            providerName: option.providerLabel,
            cancellationRequested: false
        )
        runningSpendCancel = operation.cancel
        let runToken = runningSpendStatus?.runToken
        let task = Task { @MainActor [weak self, pipelineLease] in
            guard let self else {
                if let pipelineLease {
                    pipelineLease.coordinator.endMutation(
                        projectRoot: pipelineLease.dataRoot,
                        id: pipelineLease.id
                    )
                }
                return
            }
            await ProviderStatusSignal.$observer.withValue({ [weak self] in
                Task { @MainActor in self?.recordSpendProviderStatus(runToken: runToken) }
            }) {
                await self.executeApprovedSpend(
                    approvalID: approval.id,
                    option: option,
                    operation: operation,
                    pipelineLease: pipelineLease,
                    approvedAt: approvedAt,
                    automatically: automatically
                )
            }
        }
        runningSpendTask = task
    }

    private func executeApprovedSpend(
        approvalID: String,
        option: SpendOption,
        operation: PendingSpendOperation,
        pipelineLease: SpendPipelineMutationLease?,
        approvedAt: Date,
        automatically: Bool
    ) async {
        defer {
            if let pipelineLease {
                pipelineLease.coordinator.endMutation(
                    projectRoot: pipelineLease.dataRoot,
                    id: pipelineLease.id
                )
            }
        }
        guard runningSpendStatus?.id == approvalID else { return }
        if runningSpendStatus?.cancellationRequested == true || Task.isCancelled {
            let cancelled = ToolResult.error("Generation cancelled.")
            settleRunningSpend(
                approvalID: approvalID,
                "Generation cancelled.",
                origin: operation.origin,
                taskActivity: operation.taskActivity,
                result: cancelled
            )
            return
        }
        do {
            let result = try await GenerationController.$startedAutomatically.withValue(automatically) {
                try await GenerationController.$approvedAt.withValue(approvedAt) { try await operation.execute(option) }
            }
            guard runningSpendStatus?.id == approvalID else { return }
            let message = result.content.compactMap { block -> String? in
                guard case .text(let text) = block else { return nil }
                return text
            }.joined(separator: "\n")
            settleRunningSpend(
                approvalID: approvalID,
                result.isError
                    ? "The approved operation failed: \(message)"
                    : message,
                origin: operation.origin,
                taskActivity: operation.taskActivity,
                result: result
            )
        } catch {
            guard runningSpendStatus?.id == approvalID else { return }
            let wasCancelled = runningSpendStatus?.cancellationRequested == true
                || Task.isCancelled
                || error is CancellationError
            let message: String
            if wasCancelled, error is CancellationError {
                message = "Generation cancelled."
            } else if wasCancelled {
                message = error.localizedDescription
            } else {
                message = "The approved operation failed: \(error.localizedDescription)"
            }
            let result = ToolResult.error(message)
            invokeRunningSpendCancellation()
            settleRunningSpend(
                approvalID: approvalID,
                message,
                origin: operation.origin,
                taskActivity: operation.taskActivity,
                result: result
            )
        }
    }

    private func settleRunningSpend(
        approvalID: String,
        _ text: String,
        origin: ToolCallOrigin,
        taskActivity: AgentTurnActivity?,
        result: ToolResult
    ) {
        guard runningSpendStatus?.id == approvalID else { return }
        if result.isError, let editor { editor.phaseSpendApproval.recordFailedRun(id: approvalID, editor: editor) }
        runningSpendStatus = nil
        runningSpendTask = nil
        runningSpendCancel = nil
        replacePendingSpendToolResult(result, origin: origin)
        enqueueSpendFollowUp(text, origin: origin, result: result, taskActivity: taskActivity)
    }

    func recordSpendProviderStatus(runToken: UUID?, at date: Date = Date()) {
        guard var status = runningSpendStatus, status.runToken == runToken else { return }
        status.providerConfirmedAt = date
        runningSpendStatus = status
    }

    func cancelRunningSpend() {
        guard var status = currentSpendRun,
              !status.cancellationRequested else { return }
        status.cancellationRequested = true
        runningSpendStatus = status
        invokeRunningSpendCancellation()
        runningSpendTask?.cancel()
    }

    private func invokeRunningSpendCancellation() {
        let cancel = runningSpendCancel
        runningSpendCancel = nil
        cancel?()
    }

    func declineSpend(reason: String = "The user declined the spend request.") {
        guard let operation = pendingSpendOperation else {
            clearSpendApproval(cancelling: true)
            return
        }
        let result = ToolResult.error(reason)
        replacePendingSpendToolResult(result, origin: operation.origin)
        clearSpendApproval(cancelling: true)
        enqueueSpendFollowUp(reason, origin: operation.origin, result: result, taskActivity: operation.taskActivity)
    }

    private func clearSpendApproval(cancelling: Bool) {
        spendPreparationTask?.cancel()
        spendPreparationID = nil
        let operation = pendingSpendOperation
        pendingSpendApproval = nil
        pendingSpendPhase = nil
        pendingSpendIsStoryboardSketch = false
        autoApprovingSpendPhase = nil
        spendApprovalRefresh = nil
        pendingSpendOperation = nil
        spendApprovalError = nil
        if cancelling { operation?.cancel() }
    }

    private func abandonSpendApproval() {
        let operation = pendingSpendOperation
        let abandonedApproval = pendingSpendApproval != nil || operation != nil
        if let operation {
            replacePendingSpendToolResult(
                .error("Generation approval was cancelled before it ran."),
                origin: operation.origin
            )
        }
        clearSpendApproval(cancelling: true)
        if abandonedApproval {
            if let operation { resumeToolCalls(from: operation.origin) }
        }
    }

    private func abandonRunningSpend() {
        invokeRunningSpendCancellation()
        runningSpendTask?.cancel()
        runningSpendStatus = nil
        runningSpendTask = nil
    }

    private func enqueueSpendFollowUp(
        _ text: String,
        origin: ToolCallOrigin,
        result: ToolResult? = nil,
        taskActivity: AgentTurnActivity?
    ) {
        guard origin.chatSessionID != nil else { return }
        let imageBlocks: [[String: Any]] = result?.content.compactMap { block in
            guard case .image(let base64, let mediaType) = block else { return nil }
            return [
                "type": "image",
                "source": [
                    "type": "base64",
                    "media_type": mediaType,
                    "data": base64,
                ],
            ]
        } ?? []
        pendingSpendFollowUps.append(SpendFollowUp(
            origin: origin,
            taskActivity: taskActivity,
            text: text,
            imageBlocks: imageBlocks
        ))
        Task { @MainActor [weak self] in self?.resumePendingSpendFollowUp() }
    }

    @discardableResult
    private func replacePendingSpendToolResult(
        _ result: ToolResult,
        origin: ToolCallOrigin,
        marker: String = AgentService.spendSuspensionText
    ) -> Bool {
        guard let sessionID = origin.chatSessionID else { return false }
        if sessionID == currentSessionId {
            guard Self.replacePendingSpendToolResult(result, in: &messages, marker: marker) else { return false }
            syncMessagesIntoCurrentSession()
            onSessionsChanged?()
            return true
        }
        guard let sessionIndex = sessions.firstIndex(where: { $0.id == sessionID }),
              Self.replacePendingSpendToolResult(
                  result,
                  in: &sessions[sessionIndex].messages,
                  marker: marker
              ) else { return false }
        sessions[sessionIndex].updatedAt = Date()
        onSessionsChanged?()
        return true
    }

    private static func replacePendingSpendToolResult(
        _ result: ToolResult,
        in messages: inout [AgentMessage],
        marker: String = AgentService.spendSuspensionText
    ) -> Bool {
        for messageIndex in messages.indices.reversed() {
            for blockIndex in messages[messageIndex].blocks.indices.reversed() {
                guard case .toolResult(let toolUseId, let content, _) =
                    messages[messageIndex].blocks[blockIndex],
                    content.contains(where: {
                        guard case .text(let text) = $0 else { return false }
                        return text == marker
                    })
                else { continue }
                messages[messageIndex].blocks[blockIndex] = .toolResult(
                    toolUseId: toolUseId,
                    content: result.content,
                    isError: result.isError
                )
                return true
            }
        }
        return false
    }

    @discardableResult
    func resumePendingSpendFollowUp() -> Bool {
        guard !isStreaming, !hostFollowUpStartInProgress,
              let followUpIndex = pendingSpendFollowUps.firstIndex(where: {
                  $0.origin.chatSessionID == currentSessionId
              }) else { return false }
        let followUp = pendingSpendFollowUps[followUpIndex]
        guard pendingDialog == nil,
              pendingSpendApproval == nil,
              pendingGateApproval == nil else { return false }
        if let sessionID = followUp.origin.chatSessionID {
            guard sessions.contains(where: { $0.id == sessionID }) else {
                pendingSpendFollowUps.remove(at: followUpIndex)
                resumeToolCalls(from: followUp.origin)
                return false
            }
            guard currentSessionId == sessionID else { return false }
        }
        guard prepareHostFollowUp() else { return false }
        hostFollowUpStartInProgress = true
        defer { hostFollowUpStartInProgress = false }
        prepareSpendToolCallsForFollowUp(from: followUp.origin)
        let followUpText = "Host generation result: \(followUp.text) Continue from this result; do not request the same spend approval again."
        let started = embeddedHostFollowUpSender?(
            followUpText,
            followUp.imageBlocks
        ) ?? send(
            text: followUpText,
            mentions: [],
            hidden: true,
            allowWhileBlocked: true,
            runtimeImages: Self.followUpImages(
                Self.runtimeImages(from: followUp.imageBlocks),
                backend: backend,
                in: messages
            ),
            taskActivity: continuingTaskActivity(followUp.taskActivity)
        )
        if started {
            pendingSpendFollowUps.remove(at: followUpIndex)
        } else if streamError == nil {
            streamError = .upstream(
                "Couldn't resume the agent after generation. Retry the host follow-up."
            )
        }
        return started
    }

    private func prepareHostFollowUp() -> Bool {
        if let readinessError = runtimeReadinessError {
            streamError = backend == .claudeCode && runtimeReadinessOverride == nil
                ? .authenticationRequired
                : readinessError
            return false
        }
        if let error = hostFollowUpReadinessOverride?() {
            streamError = error
            return false
        }
        return prepareWorkingCopyForTurn()
    }

    // MARK: - Gate approval (HAX G11 — a phase gate is the user's decision)

    /// The one gate decision currently waiting in the composer.
    struct PipelineRepairFailure {
        enum Kind: Equatable {
            case repeatedAttempts
            case unrequestedRevision
        }

        let tool: String
        let detail: String
        let origin: ToolCallOrigin
        var kind: Kind = .repeatedAttempts
    }
    private var pipelineRepairFailure: PipelineRepairFailure?
    var currentPipelineRepairFailure: PipelineRepairFailure? {
        guard let failure = pipelineRepairFailure,
              (failure.origin.chatSessionID == nil || failure.origin.chatSessionID == currentSessionId) else { return nil }
        return failure
    }

    func pausePipelineRepair(
        tool: String,
        detail: String,
        origin: ToolCallOrigin,
        kind: PipelineRepairFailure.Kind = .repeatedAttempts
    ) {
        pipelineRepairFailure = .init(tool: tool, detail: detail, origin: origin, kind: kind)
        suspendToolCalls(from: origin)
    }

    @ObservationIgnored
    private var userDirectionSerial = 0

    @ObservationIgnored
    private var revisionRequestSerials: [String: Int] = [:]

    func recordUserDirection() { userDirectionSerial += 1; postponedGates.removeAll() }

    @ObservationIgnored
    private var workIntervals = AgentWorkTimeIntervals()

    var currentWorkTime: AgentWorkTime? {
        guard let currentSessionId else { return nil }
        return sessions.first { $0.id == currentSessionId }?.workTime
    }

    var currentTokenUsage: AgentTokenUsage? {
        guard let currentSessionId,
              let usage = sessions.first(where: { $0.id == currentSessionId })?.tokenUsage,
              !usage.isEmpty else { return nil }
        return usage
    }

    /// Only the API-key backend reports per-request tokens; other runtimes record none.
    private func addTokenUsage(_ usage: AgentRuntimeUsage, sessionID: UUID) {
        guard backend == .anthropicAPI,
              let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        var total = sessions[index].tokenUsage ?? AgentTokenUsage()
        total.add(usage)
        guard !total.isEmpty else { return }
        sessions[index].tokenUsage = total
        updateModelRecord(sessionID: sessionID) { record in
            var tokens = record.tokens ?? AgentTokenUsage()
            tokens.add(usage)
            record.tokens = tokens
        }
    }

    func recordToolTime(_ seconds: Double, failed: Bool, origin: ToolCallOrigin) {
        addWorkTime(seconds, to: .tool, sessionID: origin.chatSessionID, failedAttempt: failed)
    }

    /// Closes the previous wait for `key`; a nil session (closed or external request) starts none.
    private func trackDecisionWait(_ key: String, sessionID: UUID?) {
        closeWorkInterval(key)
        workIntervals.begin(key, sessionID: sessionID, category: .waiting)
    }

    private func closeWorkInterval(_ key: String) {
        guard let closed = workIntervals.end(key) else { return }
        addWorkTime(closed.seconds, to: closed.category, sessionID: closed.sessionID)
    }

    private func addWorkTime(
        _ seconds: Double,
        to category: AgentWorkTime.Category,
        sessionID: UUID?,
        failedAttempt: Bool = false
    ) {
        guard let sessionID, let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        var time = sessions[index].workTime ?? AgentWorkTime()
        time.add(seconds, to: category)
        if failedAttempt { time.failedAttempts += 1 }
        sessions[index].workTime = time
    }

    /// One agent revision request per user direction; a second one without new direction is a loop.
    func admitRevisionRequest(origin: ToolCallOrigin) -> Bool {
        guard revisionRequestIsAdmissible(origin: origin) else { return false }
        noteRevisionRequest(origin: origin)
        return true
    }

    func revisionRequestIsAdmissible(origin: ToolCallOrigin) -> Bool {
        guard let key = Self.revisionRequestKey(origin) else { return true }
        return revisionRequestSerials[key] != userDirectionSerial
    }

    func noteRevisionRequest(origin: ToolCallOrigin) {
        guard let key = Self.revisionRequestKey(origin) else { return }
        revisionRequestSerials[key] = userDirectionSerial
    }

    private static func revisionRequestKey(_ origin: ToolCallOrigin) -> String? {
        switch origin {
        case .direct: nil
        case .inAppChat(let sessionID), .embeddedRuntime(let sessionID, _): sessionID.uuidString
        case .externalMCP(let sessionID): "mcp:\(sessionID.uuidString)"
        }
    }

    func clearPipelineRepair(origin: ToolCallOrigin) {
        guard let failure = pipelineRepairFailure,
              failure.origin == origin else { return }
        pipelineRepairFailure = nil
        resumeToolCalls(from: failure.origin)
    }

    func retryPipelineRepair() {
        guard !isStreaming, let failure = currentPipelineRepairFailure else { return }
        toolExecutor?.resetPipelineRepairAttempts()
        pipelineRepairFailure = nil
        if failure.origin.chatSessionID == nil {
            if failure.kind == .unrequestedRevision,
               let key = Self.revisionRequestKey(failure.origin) {
                revisionRequestSerials.removeValue(forKey: key)
            }
            resumeToolCalls(from: failure.origin)
            return
        }
        if failure.kind == .unrequestedRevision {
            enqueueGateFollowUp("The user did not ask for another revision. Continue the current phase from the current approved inputs without rewinding or regenerating approved work. If a concrete inconsistency blocks progress, state it in one sentence, name the affected artifact, and wait for the user's direction. Previous diagnostic: \(failure.detail)",
                origin: failure.origin, includeNextPhaseInstructions: true)
            return
        }
        enqueueGateFollowUp("Resume the paused \(failure.tool) repair. First read current project state, execution_input_contract and list_models.production_routes. Correct the rejected field using these contracts, preserving approved inputs and existing outputs. Do not regenerate assets or rewind phases to work around a schema error. Previous diagnostic: \(failure.detail)",
            origin: failure.origin, includeNextPhaseInstructions: true)
    }

    private(set) var pendingGateApproval: GateApproval? {
        didSet {
            guard oldValue?.id != pendingGateApproval?.id else { return }
            trackDecisionWait("gate", sessionID: pendingGateApproval?.sessionId)
        }
    }
    private(set) var gateApprovalIsWriting = false
    private(set) var gateApprovalError: String?

    @ObservationIgnored
    private var pendingGateFollowUp: GateFollowUp?

    @ObservationIgnored
    private var pendingGateOrigin: ToolCallOrigin?
    private var deferredGateContext: [UUID: [GateFollowUp]] = [:]
    private var postponedGates: [String: GateArtifactFingerprint] = [:]
    private var externalGateDecisions: [ToolCallOrigin: [ExternalGateDecision]] = [:]

    func approvalWasPostponed(phase: String, dataRoot: URL?) -> Bool {
        guard let dataRoot, let fingerprint = postponedGates[dataRoot.path + ":" + phase] else { return false }
        return fingerprint.matches(dataRoot: dataRoot)
    }

    func takeExternalGateDecisions(origin: ToolCallOrigin, dataRoot: URL) -> [ExternalGateDecision] {
        guard editor?.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) == dataRoot else { return [] }
        let decisions = externalGateDecisions.removeValue(forKey: origin) ?? []
        if let key = origin.suspensionKey, case .gate(let requestID) = suspendedToolOrigins[key],
           decisions.contains(where: { $0.requestID == requestID }) {
            resumeToolCalls(from: origin)
        }
        return decisions
    }

    func nativeGateDecision(phase: String, action: GateApproval.Action = .approve) -> GateApproval? {
        guard let editor, let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return nil }
        let url = toolExecutor?.currentArtifactURL(phase: phase, dataRoot: root)
        let path = url.flatMap { $0.path.hasPrefix(root.path + "/") ? String($0.path.dropFirst(root.path.count + 1)) : nil }
        let fingerprint = path.flatMap { path -> GateArtifactFingerprint? in
            guard let url, let hash = try? FileDigest.sha256(of: url) else { return nil }
            return .init(path: path, sha256: hash,
                lineageSHA256: try? FileDigest.sha256(of: PipelineLayout.url(PipelineLayout.lineageFile, in: root)), phase: phase)
        }
        var approval = GateApproval(phase: phase, dataRoot: root, action: action,
            declaredPack: editor.declaredPluginName, declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract, artifactFingerprint: fingerprint)
        approval.versionedArtifactPath = path.flatMap { try? PhaseArtifactVersion.versionedPath($0, dataRoot: root) }
        return approval
    }

    @ObservationIgnored let decisionDisplay = DecisionDisplayCache()

    func currentArtifactURL(phase: String, dataRoot: URL) -> URL? {
        toolExecutor?.currentArtifactURL(phase: phase, dataRoot: dataRoot)
    }

    func gateBindingIsCurrent(_ approval: GateApproval) -> Bool {
        guard let root = approval.dataRoot,
              editor?.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) == root,
              editor?.declaredPluginName == approval.declaredPack,
              editor?.declaredPluginBinding == approval.declaredBinding,
              editor?.declaredProductionContract == approval.declaredProductionContract else { return false }
        if case .rewind(let hash, _) = approval.action {
            return (try? FileDigest.sha256(of: PipelineLayout.url(PipelineLayout.gatesFile, in: root))) == hash
        }
        guard let fingerprint = approval.artifactFingerprint else {
            // Without a document to bind, the request stays current until one appears.
            guard let toolExecutor else { return false }
            guard let artifact = toolExecutor.currentArtifactURL(phase: approval.phase, dataRoot: root) else { return true }
            return !FileManager.default.fileExists(atPath: artifact.path)
        }
        return fingerprint.matches(dataRoot: root)
    }

    var newWorkBlockReason: String? { workOrderStateBlockReason ?? runtimeReadinessError?.localizedDescription }

    private var workOrderStateBlockReason: String? {
        if editor?.projectURL != nil && editor?.workingRoot == nil { return "The working copy is unavailable. Reopen this project." }
        if let blocker = composerBlocker { return blocker.reason }
        if isStreaming { return "Wait for the current AI task to finish." }
        return nil
    }

    /// Why the last work order was refused, for the caller that sent it.
    @ObservationIgnored private(set) var workOrderRefusal: String?

    /// For the control that sent it. A standing reason already shows beside every such control and ends by itself.
    var refusalOfLastOrder: String? { newWorkBlockReason == nil ? workOrderRefusal : nil }

    var sendRefusalReason: String { newWorkBlockReason ?? streamError?.localizedDescription ?? "The AI could not accept this direction. Your text is kept." }


    private enum ToolSuspension {
        case gate(String)
        case hostDecision
    }

    @ObservationIgnored
    private var suspendedToolOrigins: [ToolCallOrigin.SuspensionKey: ToolSuspension] = [:]

    private struct GateFollowUp {
        let origin: ToolCallOrigin
        let text: String
        let includeNextPhaseInstructions: Bool
    }

    private var currentGateFollowUp: GateFollowUp? {
        guard let currentSessionId,
              let pendingGateFollowUp,
              pendingGateFollowUp.origin.chatSessionID == currentSessionId else { return nil }
        return pendingGateFollowUp
    }

    func toolCallBlockReason(
        tool: ToolName,
        args: [String: Any],
        origin: ToolCallOrigin
    ) -> String? {
        guard let key = origin.suspensionKey,
              let suspension = suspendedToolOrigins[key] else { return nil }
        if tool == .getProjectState, case .externalMCP = origin, case .gate = suspension { return nil }
        if case .hostDecision = suspension {
            for (batchID, stored) in generationBatchOrigins where stored.origin.suspensionKey == key {
                guard let note = pausedBatchNote(batchID) else { continue }
                return tool == .getGenerationBatches || tool == .getProjectState ? nil : note
            }
        }
        let requestedState = args.string("state").flatMap {
            GateState(rawValue: $0)
        }
        let isApprovalRetry = (tool == .rewind && pendingGateApproval?.isRewind == true)
            || tool == .approveGate
            || (tool == .setGateState
                && requestedState.map(GateApproval.isApproval) == true)
        if isApprovalRetry,
           pendingGateApproval != nil,
           pendingGateOrigin?.suspensionKey == key {
            return nil
        }
        return "This logical agent turn is suspended at a host decision. "
            + "Do not run more tools from it; wait for the host follow-up or start a fresh MCP session."
    }

    func mediaOrganizationRefusal(tool: ToolName, origin: ToolCallOrigin) -> String? {
        guard let activity = taskActivity(from: origin), activity.mediaOrganizationScope != nil else { return nil }
        let readOnly: Set<ToolName> = [.getMedia, .listFolders, .inspectMedia, .getTranscript, .searchMedia, .getTimeline, .inspectTimeline]
        if readOnly.contains(tool) || (tool == .proposeMediaOrganization && !activity.mediaOrganizationFinished) { return nil }
        return "This organization task may inspect media and, before its decision, propose_media_organization only. Native approval applies selected changes; direct mutation is unavailable. Do not repeat a completed or dismissed proposal."
    }

    func captionRevisionRefusal(tool: ToolName, origin: ToolCallOrigin) -> String? {
        guard let activity = taskActivity(from: origin), activity.captionRevisionScope != nil else { return nil }
        let readOnly: Set<ToolName> = [.getMedia, .inspectMedia, .getTranscript, .getTimeline, .inspectTimeline]
        if readOnly.contains(tool) || (tool == .proposeCaptionRevision && !activity.captionRevisionFinished) { return nil }
        return "This caption revision task may inspect and propose_caption_revision only. Native approval applies selected changes; direct mutation is unavailable. Do not repeat a completed or dismissed proposal."
    }

    func captionRevisionScope(from origin: ToolCallOrigin) -> CaptionRevisionScope? {
        taskActivity(from: origin)?.captionRevisionScope
    }

    func mediaOrganizationScope(from origin: ToolCallOrigin) -> MediaOrganizationScope? {
        taskActivity(from: origin)?.mediaOrganizationScope
    }

    private func taskActivity(from origin: ToolCallOrigin) -> AgentTurnActivity? {
        guard origin.chatSessionID == currentSessionId, origin.chatSessionID != nil else { return nil }
        return currentTaskActivity
    }

    /// Earlier builds saved a question without its task. Its chat still shows which turn asked it.
    private func taskOfSavedQuestion(_ dialog: AgentDialog) -> AgentTurnActivity? {
        let production = editor?.projectState?.nextPhaseName.map {
            AgentTurnActivity(title: String(localized: "Continue production"), phase: $0)
        }
        if dialog.workflowDecision != nil || dialog.purpose == .storyDecision { return production }
        for message in messages.reversed() where message.role == .user {
            guard message.blocks.contains(where: { if case .text = $0 { return true }; return false }) else { continue }
            guard let presentation = message.userPresentation else {
                // The app continues production in a hidden turn; words the user typed start a free one.
                return message.hidden ? production : nil
            }
            if let order = AgentTurnActivity.workOrder(presentation) { return order }
            // An earlier answer continues the task before it.
            if message.hidden { return nil }
        }
        return nil
    }

    private func continuingTaskActivity(_ activity: AgentTurnActivity?) -> AgentTurnActivity? {
        guard let activity else { return nil }
        if let phase = activity.phase, let current = editor?.projectState?.nextPhaseName,
           phase != current { return nil }
        return activity
    }

    private func suspendToolCalls(from origin: ToolCallOrigin, for reason: ToolSuspension = .hostDecision) {
        if let key = origin.suspensionKey {
            suspendedToolOrigins[key] = reason
        }
    }

    private func resumeToolCalls(from origin: ToolCallOrigin) {
        if let key = origin.suspensionKey {
            suspendedToolOrigins.removeValue(forKey: key)
        }
    }

    private func prepareToolCallsForFollowUp(from origin: ToolCallOrigin) {
        switch origin {
        case .inAppChat:
            resumeToolCalls(from: origin)
        case .embeddedRuntime:
            rotateRuntime()
        case .direct, .externalMCP:
            break
        }
    }

    private func prepareSpendToolCallsForFollowUp(from origin: ToolCallOrigin) {
        switch origin {
        case .embeddedRuntime:
            resumeToolCalls(from: origin)
        default:
            prepareToolCallsForFollowUp(from: origin)
        }
    }

    /// Keeps retries idempotent while one approval card is open.
    func requestGateApproval(
        _ approval: GateApproval,
        origin: ToolCallOrigin = .direct
    ) throws -> GateApprovalRequest {
        if let root = approval.dataRoot, let editor {
            guard let home = editor.workingRoot, DataRootResolver.dataRoot(of: home) == root,
                  editor.declaredPluginName == approval.declaredPack,
                  editor.declaredPluginBinding == approval.declaredBinding,
                  editor.declaredProductionContract == approval.declaredProductionContract else {
                throw ToolError("The approval belongs to a different project or production workflow. Request it again from the current project.",
                                kind: .reviewChangedSource)
            }
        }
        if approval.isRewind && approval.reopen == nil {
            throw ToolError("State the proposed change and reason for reopening this phase in plain language.")
        }
        if let root = approval.dataRoot, !approval.isRewind,
           approvalWasPostponed(phase: approval.phase, dataRoot: root) {
            throw ToolError("The user postponed this version. Wait for new user direction before requesting its approval again.")
        }
        var scoped = approval.scoped(to: origin.chatSessionID)
        if let root = approval.dataRoot, let path = approval.artifactFingerprint?.path {
            do { scoped.versionedArtifactPath = try PhaseArtifactVersion.versionedPath(path, dataRoot: root) } catch {
                throw ToolError("The versions of \(PhaseDisplay.label(approval.phase)) could not be read, so its approval was not requested: "
                    + error.localizedDescription)
            }
        }
        scoped.priorApproval = GateApproval.priorApproval(
            phase: approval.phase,
            in: sessions.flatMap { $0.approvalEvidence ?? [] }
        )
        scoped.priorChanges = GateApproval.priorChanges(
            prior: scoped.priorApproval,
            fingerprint: approval.artifactFingerprint,
            dataRoot: approval.dataRoot
        )
        if let pending = pendingGateApproval {
            if origin != pendingGateOrigin { suspendToolCalls(from: origin) }
            return GateApprovalRequest(
                approval: pending,
                isNew: false,
                matchesRequestedApproval: pending.matchesRequest(scoped)
            )
        }
        guard pendingDialog == nil,
              pendingSpendApproval == nil,
              pendingSpendOperation == nil,
              editor?.generationBatchCoordinator.pending == nil,
              nativeGateMutationID == nil, !gateApprovalIsWriting else {
            throw ToolError(
                "The composer already has a host-owned decision. Do not replace or duplicate it; stop and wait for the user."
            )
        }
        if currentSessionId == nil { newChat() }
        editor?.agentPanelVisible = true
        gateApprovalError = nil
        suspendToolCalls(from: origin, for: .gate(scoped.id))
        pendingGateOrigin = origin
        pendingGateApproval = scoped
        return GateApprovalRequest(approval: scoped, isNew: true, matchesRequestedApproval: true)
    }

    /// Without any chat there is no earlier evidence a later comparison could misread.
    func recordApprovalEvidence(_ evidence: GateApprovalEvidence, sessionID: UUID? = nil) {
        guard let index = sessionID.flatMap({ id in sessions.firstIndex { $0.id == id } })
            ?? currentSessionId.flatMap({ id in sessions.firstIndex { $0.id == id } })
            ?? sessions.indices.first else { return }
        sessions[index].approvalEvidence = (sessions[index].approvalEvidence ?? []) + [evidence]
        onSessionsChanged?()
    }

    /// Applies the decision locally and resumes its originating in-app turn when possible.
    @discardableResult
    func resolveGate(_ decision: GateDecision, approvalID: String) async -> ToolResult? {
        guard let approval = pendingGateApproval, approval.id == approvalID,
              !gateApprovalIsWriting else { return nil }
        let origin = pendingGateOrigin ?? .direct
        let requestProjectGenerationID = projectGenerationID
        switch decision {
        case .dismissed:
            guard !gateBindingIsCurrent(approval) else { return .error("This request is still current.") }
            pendingGateApproval = nil
            pendingGateOrigin = nil
            gateApprovalError = nil
            resumeToolCalls(from: origin)
            return .ok("The out-of-date request was dismissed. No approval was changed.")
        case .declined, .changesRequested:
            let note: String?
            if case .changesRequested(let value) = decision {
                guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !approval.isRewind else { return .error("Enter the changes you want.") }
                if let root = approval.dataRoot,
                   editor?.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) != nil
                    || approval.dataRoot.flatMap({ editor?.pipelinePhaseRunCoordinator.activeMutation(projectRoot: $0) }) != nil {
                    gateApprovalError = "Wait for the current phase operation before sending changes. Your note is kept."
                    return .error(gateApprovalError!)
                }
                guard gateBindingIsCurrent(approval) else {
                    gateApprovalError = "This request is out of date. Dismiss it and review the current document."
                    return .error(gateApprovalError!)
                }
                if origin.chatSessionID != nil,
                   (pendingGateFollowUp != nil || runtimeReadinessError != nil) {
                    gateApprovalError = runtimeReadinessError?.localizedDescription ?? "Finish the current handover first. Your note is kept."
                    return .error(gateApprovalError!)
                }
                note = value
            } else { note = nil }
            let message = note.map {
                "The user requested changes to \(approval.versionedPhaseLabel):\n" + $0
                    + "\nRevise this phase from that direction, write a new version where versioned, and present it for review. Never approve it yourself."
            } ?? "The user chose Later for \(approval.decisionTitle). Preserve approved artifacts and do not retry this request without new user direction. Do not advance or claim the gate was approved."
            pendingGateApproval = nil
            pendingGateOrigin = nil
            gateApprovalError = nil
            if note != nil { recordUserDirection() }
            recordGateDecision(approval, state: .declined,
                               note: note ?? (approval.isRewind ? approval.notes : nil), origin: origin)
            if let root = approval.dataRoot, let fingerprint = approval.artifactFingerprint, note == nil {
                postponedGates[root.path + ":" + approval.phase] = fingerprint
            }
            if case .externalMCP = origin {
                externalGateDecisions[origin, default: []].append(.init(requestID: approval.id,
                    phase: approval.phase, decision: note == nil ? "later" : "changes_requested", note: note, message: message))
                Task { @MainActor [weak self] in await self?.editor?.refreshEngineState() }
            } else if let session = origin.chatSessionID {
                if note != nil { enqueueGateFollowUp(message, origin: origin) }
                else {
                    deferredGateContext[session, default: []].append(GateFollowUp(origin: origin, text: message, includeNextPhaseInstructions: false))
                }
            }
            return .ok(note == nil ? "The user did not approve \(approval.phaseLabel)." : message)
        case .approved:
            guard !gateApprovalIsWriting else {
                return .error("The approval is already being applied.")
            }
            guard let toolExecutor else {
                return recordGateApprovalFailure(
                    "The gate writer is unavailable. The approval request remains open.",
                    kind: .hostBusy,
                    approval: approval, origin: origin
                )
            }
            gateApprovalIsWriting = true
            defer { gateApprovalIsWriting = false }
            do {
                let payload = try await toolExecutor.commitGateApproval(approval)
                guard projectGenerationID == requestProjectGenerationID else { return .ok(payload) }
                if pendingGateApproval?.id == approval.id {
                    pendingGateApproval = nil
                    pendingGateOrigin = nil
                    gateApprovalError = nil
                }
                recordApprovalEvidence(Self.evidence(for: approval), sessionID: approval.sessionId)
                recordGateDecision(approval, state: approval.isRewind ? .rewound : .approved,
                                   note: approval.isRewind ? approval.notes : nil, origin: origin)
                if approval.sessionId != nil {
                    enqueueGateFollowUp(
                        "The user confirmed \(approval.decisionTitle), and the host applied this decision: \(payload) "
                            + "Continue from the updated project state; do not request this approval again.",
                        origin: origin,
                        includeNextPhaseInstructions: true
                    )
                } else {
                    if case .externalMCP = origin {
                        externalGateDecisions[origin, default: []].append(.init(requestID: approval.id,
                            phase: approval.phase, decision: approval.isRewind ? "reopened" : "approved", note: approval.notes, message: payload))
                        resumeToolCalls(from: origin)
                    }
                    Task { @MainActor [weak self] in await self?.editor?.refreshEngineState() }
                }
                return .ok(payload)
            } catch let error as ToolError {
                guard projectGenerationID == requestProjectGenerationID else { return .error(error.message) }
                return recordGateApprovalFailure(
                    error.message,
                    kind: error.kind,
                    approval: approval, origin: origin
                )
            } catch {
                guard projectGenerationID == requestProjectGenerationID else { return .error(error.localizedDescription) }
                return recordGateApprovalFailure(
                    error.localizedDescription,
                    kind: .agentCorrection,
                    approval: approval, origin: origin
                )
            }
        }
    }

    func recordGateDecision(_ approval: GateApproval, state: AgentHostStateRecord.State,
                            note: String?, origin: ToolCallOrigin = .direct) {
        let record = AgentHostStateRecord(id: UUID(), state: state, phase: approval.phase,
            toolName: approval.sourceToolName, action: .none,
            artifactPath: approval.versionedArtifactPath ?? approval.artifactFingerprint?.path,
            byteComparison: nil, previousSHA256: nil, currentSHA256: approval.artifactFingerprint?.sha256,
            resetPhases: approval.resetPhases, note: note)
        let message = AgentMessage(role: .assistant, blocks: [], hostStateRecords: [record])
        if let sessionID = origin.chatSessionID, sessionID != currentSessionId,
           let index = sessions.firstIndex(where: { $0.id == sessionID }) {
            sessions[index].messages.append(message)
            onSessionsChanged?()
        } else {
            if currentSessionId == nil { newChat() }
            messages.append(message)
            checkpointCurrentSession()
        }
    }

    private func recordGateApprovalFailure(
        _ reason: String,
        kind: ToolFailureKind,
        approval: GateApproval,
        origin: ToolCallOrigin
    ) -> ToolResult {
        let message = "Couldn't approve \(approval.phaseLabel): \(reason)"
        if pendingGateApproval?.id == approval.id {
            gateApprovalError = message
            if kind == .approvalStructure
                || kind == .reviewChangedSource
                || kind == .agentCorrection
                || kind == .phaseRecordRepair {
                pendingGateApproval = nil
                pendingGateOrigin = nil
            }
        }
        recordHostState(
            AgentHostStateRecord(
                id: approval.sourceHostStateID,
                toolUseID: approval.sourceToolUseID,
                state: .approvalFailed,
                phase: approval.phase,
                toolName: approval.sourceToolName,
                action: kind.hostAction,
                artifactPath: approval.versionedArtifactPath ?? approval.artifactFingerprint?.path,
                byteComparison: nil,
                previousSHA256: nil,
                currentSHA256: approval.artifactFingerprint?.sha256
            ),
            origin: origin,
            toolUseID: approval.sourceToolUseID,
            turnReference: approval.sourceHostTurnReference
        )
        // An open card is the user's to answer. A handover waiting behind it could not start and would block the changes sent from it.
        guard pendingGateApproval?.id != approval.id else { return .error(message) }
        enqueueGateFollowUp(
            "The user approved \(approval.phaseLabel), but the host could not write the gate: \(reason) "
                + "Correct the stated cause before requesting approval again. "
                + "Do not claim approval, invent a support team, or ask the user to restart the app.",
            origin: origin
        )
        return .error(message)
    }

    /// The refusal named edits the user has discarded since.
    func clearBriefApprovalError() {
        guard pendingGateApproval?.phase == "brief", !gateApprovalIsWriting else { return }
        gateApprovalError = nil
    }

    private func enqueueGateFollowUp(
        _ text: String,
        origin: ToolCallOrigin,
        includeNextPhaseInstructions: Bool = false
    ) {
        guard origin.chatSessionID != nil else { return }
        pendingGateFollowUp = GateFollowUp(
            origin: origin,
            text: text,
            includeNextPhaseInstructions: includeNextPhaseInstructions
        )
        Task { @MainActor [weak self] in await self?.preparePendingGateFollowUp() }
    }

    private func preparePendingGateFollowUp() async {
        guard !isStreaming, currentGateFollowUp != nil else { return }
        await editor?.refreshEngineState()
    }

    @discardableResult
    func resumePendingGateFollowUp(nextPhasePrompt: String? = nil) -> Bool {
        guard !isStreaming, !hostFollowUpStartInProgress,
              let followUp = pendingGateFollowUp else { return false }
        guard pendingDialog == nil,
              pendingSpendApproval == nil,
              pendingGateApproval == nil else { return false }
        if let sessionId = followUp.origin.chatSessionID {
            guard sessions.contains(where: { $0.id == sessionId }) else {
                pendingGateFollowUp = nil
                resumeToolCalls(from: followUp.origin)
                return false
            }
            guard sessionId == currentSessionId else { return false }
        }
        guard prepareHostFollowUp() else { return false }
        hostFollowUpStartInProgress = true
        defer { hostFollowUpStartInProgress = false }
        prepareToolCallsForFollowUp(from: followUp.origin)
        let phasePrompt = followUp.includeNextPhaseInstructions
            ? nextPhasePrompt
            : nil
        let text = [followUp.text, phasePrompt]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        let started = send(
            text: text,
            mentions: [],
            hidden: true,
            allowWhileBlocked: true,
            taskActivity: editor?.projectState?.nextPhaseName.map {
                AgentTurnActivity(title: "Continue production", phase: $0)
            }
        )
        if started {
            pendingGateFollowUp = nil
        } else if streamError == nil {
            streamError = .upstream(
                "Couldn't resume the agent after approval. Retry the host follow-up."
            )
        }
        return started
    }

    var hasPendingHostFollowUp: Bool {
        currentSpendFollowUp != nil
            || currentGateFollowUp != nil
    }

    /// The approved handoff holds until the user picks the story material in the Brief.
    var awaitsStoryChoice: Bool {
        guard currentGateFollowUp != nil, currentSpendFollowUp == nil, let editor,
              editor.declaredProductionContract == .current, editor.declaredPluginBinding == nil,
              editor.projectState?.nextPhaseName == "brief",
              let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return false }
        // The choice is a file; the revision tells observers to read it again.
        _ = editor.engineStateRevision
        return (try? PipelineStorySourceWriter.confirmedSelection(dataRoot: root,
            workflowID: HostWorkflowKey.core(.current).contractID)) == nil
    }

    func retryPendingHostFollowUp() {
        guard hasPendingHostFollowUp, !isStreaming else { return }
        streamError = nil
        if currentSpendFollowUp != nil {
            _ = resumePendingSpendFollowUp()
        } else {
            Task { @MainActor [weak self] in
                await self?.preparePendingGateFollowUp()
            }
        }
    }

    private func abandonGateApproval() {
        pipelineRepairFailure = nil
        toolExecutor?.resetPipelineRepairAttempts()
        pendingGateApproval = nil
        pendingGateOrigin = nil
        gateApprovalError = nil
        pendingGateFollowUp = nil
        suspendedToolOrigins.removeAll()
    }

    private static let clipMentionLabelMaxLength = 24

    /// Bumped to ask the input field to take focus (e.g. after the plugin launcher inserts a command
    /// that still needs an argument). `AgentInputBox` observes this and focuses its editor.
    private(set) var focusInputRequestTick = 0

    func recordComposerFocus(_ focused: Bool, for sessionID: UUID? = nil) {
        guard sessionID == nil || sessionID == currentSessionId else { return }
        if focused || !isComposerBlocked {
            composerWantsFocus = focused
        }
    }

    func restoreComposerFocus() {
        guard composerWantsFocus, !isComposerBlocked else { return }
        focusInputRequestTick &+= 1
    }

    @discardableResult
    func stageTask(_ task: PendingFunction) -> Bool {
        guard !isStreaming, !isComposerBlocked else { return false }
        var staged = task
        if staged.originContext == nil, let editor {
            staged.originContext = AgentTaskSelectionContext.capture(editor: editor).hint
        }
        editor?.agentPanelVisible = true
        pendingFunction = staged
        recordComposerFocus(true)
        restoreComposerFocus()
        return true
    }

    func replyTask(to messageID: UUID) -> PendingFunction? {
        guard messages.contains(where: { $0.id == messageID && $0.role == .assistant }) else { return nil }
        let title = transcript.finishedResults.first { $0.message.id == messageID }?.title ?? String(localized: "Agent message")
        return PendingFunction(title: String(localized: "Reply to \(title)"), systemImage: "arrowshape.turn.up.left",
            prompt: "Answer the agent's preceding message. Treat the supplied text as an answer, not as a new project-change request. Preserve all phase and spending approval requirements.",
            requiresDirection: true, replyToMessageID: messageID)
    }

    /// What the activity input sends: the staged task, else an answer to the newest finished result, else a plain message.
    var composerTask: PendingFunction {
        if let pendingFunction { return pendingFunction }
        if let result = transcript.finishedResults.last, let reply = replyTask(to: result.message.id) {
            return reply
        }
        return PendingFunction(title: String(localized: "Message"), systemImage: "text.bubble",
            prompt: "Answer or carry out the user's message. Preserve all phase and spending approval requirements.",
            requiresDirection: true)
    }

    @discardableResult
    func stageReply(to messageID: UUID) -> Bool {
        guard let reply = replyTask(to: messageID) else { return false }
        pendingFunction = reply
        editor?.agentPanelVisible = true
        composerWantsFocus = true
        focusInputRequestTick &+= 1
        return true
    }

    func prefillInput(_ text: String) {
        editor?.agentPanelVisible = true
        draft = text
        mentions.removeAll()
        pendingFunction = nil
        composerWantsFocus = true
        focusInputRequestTick &+= 1
    }

    var canAttachTaskReference: Bool { !isStreaming && !isComposerBlocked }

    private func prepareReferenceTask() -> Bool {
        stageTask(pendingFunction ?? PendingFunction(
            title: "Apply a project change", systemImage: "pencil",
            prompt: "Apply the requested change using the attached references. Respect the current phase and approval gates. Ask for clarification when the requested change is ambiguous.",
            requiresDirection: true
        ))
    }

    static func hasWorkOrderDirection(_ direction: String, mentions: [AgentMention]) -> Bool {
        let names = mentions.map(\.displayName).sorted { $0.count > $1.count }
        let text = names.reduce(direction) { $0.replacingOccurrences(of: "@" + $1, with: "") }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func attachMention(for asset: MediaAsset) {
        guard !asset.isGenerating, prepareReferenceTask() else { return }
        pruneDetachedMentions()
        guard !mentions.contains(where: { $0.mediaRef == asset.id && !$0.referencesTimelineContext }) else { return }
        let displayName = Self.disambiguatedMentionName(for: asset, existing: mentions)
        appendMentionToken(displayName)
        mentions.append(AgentMention(displayName: displayName, mediaRef: asset.id, type: asset.type))
    }

    func attachMentions(forClipIds clipIds: [String]) {
        guard let editor, !clipIds.isEmpty else { return }
        let references = Self.clipMentionReferences(for: clipIds, editor: editor)
        guard !references.isEmpty, prepareReferenceTask() else { return }
        pruneDetachedMentions()

        let existingClipIds = Set(mentions.compactMap(\.clipId))
        for ref in references where !existingClipIds.contains(ref.clip.id) {
            let displayName = Self.disambiguatedClipMentionName(
                for: ref.clip,
                label: ref.label,
                trackLabel: ref.trackLabel,
                fps: editor.timeline.fps,
                existing: mentions
            )
            appendMentionToken(displayName)
            mentions.append(AgentMention(
                displayName: displayName,
                mediaRef: ref.clip.mediaRef,
                type: ref.clip.mediaType,
                clipId: ref.clip.id
            ))
        }
    }

    func attachSelectedTimelineRangeMention() {
        guard let editor, let range = editor.validSelectedTimelineRange,
              prepareReferenceTask() else { return }
        pruneDetachedMentions()

        let timelineRange = AgentTimelineRangeMention(range: range, fps: editor.timeline.fps)
        guard !mentions.contains(where: { $0.timelineRange == timelineRange }) else { return }

        let displayName = Self.disambiguatedTimelineRangeMentionName(for: timelineRange, existing: mentions)
        appendMentionToken(displayName)
        mentions.append(AgentMention(displayName: displayName, timelineRange: timelineRange))
    }

    private func pruneDetachedMentions() {
        mentions.removeAll { !draft.contains("@\($0.displayName)") }
    }

    private func appendMentionToken(_ displayName: String) {
        let needsSpace = !draft.isEmpty && !draft.hasSuffix(" ") && !draft.hasSuffix("\n")
        draft += (needsSpace ? " " : "") + "@\(displayName) "
    }

    static func disambiguatedMentionName(for asset: MediaAsset, existing: [AgentMention]) -> String {
        let base = asset.mentionDisplayName
        if !existing.contains(where: { $0.displayName == base && $0.mediaRef != asset.id }) {
            return base
        }
        let short = String(asset.id.prefix(6))
        return "\(base)#\(short)"
    }

    static func disambiguatedClipMentionName(
        for clip: Clip,
        label: String,
        trackLabel: String,
        fps: Int,
        existing: [AgentMention]
    ) -> String {
        let shortLabel = compactClipMentionLabel(label)
        let base = AgentMention.makeDisplayName(
            from: "\(shortLabel)-\(trackLabel)-\(formatTimecode(frame: clip.startFrame, fps: fps))"
        )
        let fallback = "Clip-\(String(clip.id.prefix(6)))"
        let candidate = base.isEmpty ? fallback : base
        if !existing.contains(where: { $0.displayName == candidate && $0.clipId != clip.id }) {
            return candidate
        }
        let short = String(clip.id.prefix(6))
        return "\(candidate)#\(short)"
    }

    private static func compactClipMentionLabel(_ label: String) -> String {
        let display = AgentMention.makeDisplayName(from: label)
        guard display.count > clipMentionLabelMaxLength else { return display }
        let end = display.index(display.startIndex, offsetBy: clipMentionLabelMaxLength)
        return String(display[..<end]).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    static func disambiguatedTimelineRangeMentionName(
        for range: AgentTimelineRangeMention,
        existing: [AgentMention]
    ) -> String {
        let base = AgentMention.makeDisplayName(from: "Range-\(range.startTimecode)-\(range.endTimecode)")
        let fallback = "Range-\(range.startFrame)-\(range.endFrame)"
        let candidate = base.isEmpty ? fallback : base
        if !existing.contains(where: { $0.displayName == candidate && $0.timelineRange != range }) {
            return candidate
        }
        return "\(candidate)#\(range.startFrame)-\(range.endFrame)"
    }

    private struct ClipMentionReference {
        let clip: Clip
        let label: String
        let trackLabel: String
    }

    private static func clipMentionReferences(for clipIds: [String], editor: EditorViewModel) -> [ClipMentionReference] {
        let requested = Set(clipIds)
        var refs: [ClipMentionReference] = []
        for (trackIndex, track) in editor.timeline.tracks.enumerated() {
            let trackLabel = editor.timelineTrackDisplayLabel(at: trackIndex)
            for clip in track.clips where requested.contains(clip.id) {
                refs.append(ClipMentionReference(
                    clip: clip,
                    label: editor.clipDisplayLabel(for: clip),
                    trackLabel: trackLabel
                ))
            }
        }
        return refs
    }

    weak var editor: EditorViewModel? {
        didSet { toolExecutor = editor.map { toolExecutorFactory?($0) ?? ToolExecutor(editor: $0) } }
    }
    private var toolExecutor: ToolExecutor?
    private var currentTask: Task<Void, Never>?

    @ObservationIgnored
    private var runtimeAdapter: (any AgentRuntimeAdapter)?

    @ObservationIgnored
    private var runtimeContextSignature: String?

    @ObservationIgnored
    private var runtimeSessionID: UUID?

    @ObservationIgnored
    private var runtimeGenerationID: UUID?

    @ObservationIgnored
    private var pendingProviderPrefixDigest: String?

    private(set) var lastRuntimeUsage: AgentRuntimeUsage?

    var runtimeDescriptor: AgentRuntimeDescriptor {
        if let runtimeAdapter { return runtimeAdapter.descriptor }
        let toolNames: Set<String> = toolExecutor == nil
            ? []
            : Set(ToolDefinitions.all.map { $0.name.rawValue })
        let pluginDirectories = backend == .claudeCode ? configuredPluginDirectories() : []
        let externalMCPServers = backend == .claudeCode
            ? ClaudeCodeRuntime.externalMcpServers()
            : [:]
        return backend.runtimeDescriptor(
            toolNames: toolNames,
            providerExtensions: configuredProviderExtensions(
                pluginDirectories: pluginDirectories,
                externalMCPServers: externalMCPServers
            )
        )
    }

    func loadSessions(from projectURL: URL?) {
        isRestoringComposer = true
        defer { isRestoringComposer = false }
        // Opening a project tears down any runtime from the previous one: its `claude` process has the
        // OLD working directory, so reusing it would run the new project's turns against the wrong folder.
        abandonDialog()
        dialogOrigins.removeAll()
        dialogActivities.removeAll()
        oneTimeModelChoices.removeAll()
        oneTimeBatchJobs.removeAll()
        abandonGateApproval()
        abandonSpendApproval()
        abandonRunningSpend()
        pendingSpendFollowUps.removeAll()
        currentTask?.cancel()
        currentTask = nil
        projectGenerationID = UUID()
        hostTurnReferences.removeAll()
        rotateRuntime()
        composerStates.removeAll()
        externalGateDecisions.removeAll()
        deferredGateContext.removeAll()
        postponedGates.removeAll()
        let loadedSessions = ChatSessionStore.load(from: projectURL).filter(\.hasPersistedContent)
        let resumeID = loadedSessions.first { $0.isOpen && $0.decision?.belongs(to: $0.id) == true }?.id
            ?? loadedSessions.first { $0.isOpen && $0.draft?.isEmpty == false }?.id
            ?? loadedSessions.first { $0.isOpen && !$0.messages.isEmpty }?.id
            ?? loadedSessions.first { !$0.messages.isEmpty }?.id
        sessions = loadedSessions
            .map {
                var session = $0
                session.isOpen = false
                return session
            }
            .sorted { $0.updatedAt > $1.updatedAt }

        if let resumeID, let index = sessions.firstIndex(where: { $0.id == resumeID }) {
            sessions[index].isOpen = true
            currentSessionId = resumeID
            messages = sessions[index].messages
        } else {
            let session = ChatSession()
            sessions.insert(session, at: 0)
            currentSessionId = session.id
            messages = []
        }
        isStreaming = false
        draft = ""
        mentions.removeAll()
        pendingFunction = nil
        composerHeight = Self.preferredComposerHeight
        composerWantsFocus = false
        if let resumeID, loadedSessions.first(where: { $0.id == resumeID })?.isOpen == true {
            restoreComposerState(for: resumeID)
            restoreDecision(for: resumeID)
        }
        streamError = nil
        toolExecutor?.resetFeedbackState()
        editor?.resetWorkflowForSessionReload()
    }

    var canStartNewConversation: Bool {
        guard !isComposerBlocked, !isStreaming else { return false }
        return currentSessionId == nil || !messages.isEmpty
            || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !mentions.isEmpty || pendingFunction != nil || streamError != nil
    }

    @discardableResult
    func startNewConversation() -> Bool {
        guard canStartNewConversation else { return false }
        newChat()
        composerWantsFocus = true
        focusInputRequestTick &+= 1
        return true
    }

    func newChat() {
        saveComposerState()
        currentTask?.cancel()
        abandonSessionDialog()
        abandonSpendApproval()
        // The runtime process IS a single conversation kept alive for the whole session — a fresh chat
        // must therefore START a fresh process, or it would silently continue the previous conversation.
        rotateRuntime()
        syncMessagesIntoCurrentSession()
        if let id = currentSessionId,
           let idx = sessions.firstIndex(where: { $0.id == id }),
           sessions[idx].messages.isEmpty,
           composerStateIsEmpty(for: id) {
            let evidence = sessions[idx].approvalEvidence
            sessions.remove(at: idx)
            composerStates.removeValue(forKey: id)
            var session = ChatSession()
            session.approvalEvidence = evidence
            sessions.insert(session, at: 0)
        } else {
            sessions.insert(ChatSession(), at: 0)
        }
        let session = sessions[0]
        currentSessionId = session.id
        messages = []
        isStreaming = false          // a cancelled first-send encode never had a runtime to stop
        restoreComposerState(for: session.id)
        streamError = nil
        toolExecutor?.resetFeedbackState()
        onSessionsChanged?()
    }

    var openSessions: [ChatSession] { sessions.filter { $0.isOpen } }

    func sessionAttention(for id: UUID) -> ChatSessionAttention? {
        let isCurrent = id == currentSessionId
        if let dialog = pendingDialog {
            let owner = dialogOrigins[dialog.id]?.chatSessionID
            if owner == id || (owner == nil && isCurrent) { return .actionRequired }
        }
        if pendingSpendApproval != nil {
            let owner = pendingSpendOperation?.origin.chatSessionID
            if owner == id || (owner == nil && isCurrent) { return .actionRequired }
        }
        if let batch = editor?.generationBatchCoordinator.pending {
            let owner = generationBatchOrigins[batch.id]?.origin.chatSessionID
            if owner == id || (owner == nil && isCurrent) { return .actionRequired }
        }
        if let paused = editor?.generationBatchCoordinator.pausedBatches,
           generationBatchOrigins.contains(where: { $0.value.origin.chatSessionID == id && paused[$0.key] != nil }) {
            return .actionRequired
        }
        if let approval = pendingGateApproval,
           approval.sessionId == id || (approval.sessionId == nil && isCurrent) {
            return .actionRequired
        }
        if (isCurrent && isStreaming)
            || generationBatchOrigins.values.contains(where: { $0.origin.chatSessionID == id })
            || runningSpendStatus?.chatSessionID == id
            || (isCurrent && runningSpendStatus?.chatSessionID == nil
                && runningSpendStatus != nil) {
            return .running
        }
        if pendingSpendFollowUps.contains(where: { $0.origin.chatSessionID == id })
            || pendingGateFollowUp?.origin.chatSessionID == id {
            return .unreadResult
        }
        return nil
    }

    func selectSession(_ id: UUID) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        guard currentSessionId != id else {
            if !sessions[idx].isOpen {
                sessions[idx].isOpen = true
                onSessionsChanged?()
            }
            return
        }
        saveComposerState()
        currentTask?.cancel()
        abandonSessionDialog()
        abandonSpendApproval()
        syncMessagesIntoCurrentSession()
        if !sessions[idx].isOpen {
            sessions[idx].isOpen = true
            onSessionsChanged?()
        }
        // Rotate to this chat's runtime: change current FIRST so the old runtime's late callbacks no-op
        // (they're bound to the previous chat), then tear it down. The next send rebuilds + `--resume`s
        // the selected chat, reseeded from its transcript.
        currentSessionId = id
        messages = sessions[idx].messages
        restoreComposerState(for: id)
        restoreDecision(for: id)
        isStreaming = false
        rotateRuntime()
        streamError = nil
        if currentSpendFollowUp != nil {
            Task { @MainActor [weak self] in self?.resumePendingSpendFollowUp() }
        } else if currentGateFollowUp != nil {
            Task { @MainActor [weak self] in
                await self?.preparePendingGateFollowUp()
            }
        }
    }

    func selectAdjacentOpenSession(offset: Int) {
        guard !isComposerBlocked, !isStreaming else { return }
        let ids = openSessions.map(\.id)
        guard ids.count > 1, let currentSessionId,
              let currentIndex = ids.firstIndex(of: currentSessionId) else { return }
        let nextIndex = (currentIndex + offset % ids.count + ids.count) % ids.count
        selectSession(ids[nextIndex])
    }

    func closeTab(_ id: UUID) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].isOpen = false
        if currentSessionId == id {
            saveComposerState()
            // Closing the active tab mid-stream: stop the stream and keep its partial reply with
            // THIS session — otherwise the still-running task appends into the next tab's messages.
            currentTask?.cancel()
            abandonSessionDialog()
            abandonSpendApproval()
            isStreaming = false
            syncMessagesIntoCurrentSession()
            if let next = sessions.first(where: { $0.isOpen }) {
                currentSessionId = next.id
                messages = next.messages
                restoreComposerState(for: next.id)
                rotateRuntime()
            } else {
                newChat()
                return
            }
        }
        onSessionsChanged?()
    }

    func deleteSession(_ id: UUID) {
        deferredGateContext.removeValue(forKey: id)
        suspendedToolOrigins.removeValue(forKey: .inAppChat(id))
        let deletingActive = currentSessionId == id
        if deletingActive {
            saveComposerState()
        }
        if runningSpendStatus?.chatSessionID == id {
            abandonRunningSpend()
        }
        let discardedSpendFollowUps = pendingSpendFollowUps.filter {
            $0.origin.chatSessionID == id
        }
        pendingSpendFollowUps.removeAll { $0.origin.chatSessionID == id }
        for followUp in discardedSpendFollowUps {
            resumeToolCalls(from: followUp.origin)
        }
        if let followUp = pendingGateFollowUp,
           followUp.origin.chatSessionID == id {
            pendingGateFollowUp = nil
            resumeToolCalls(from: followUp.origin)
        }
        forgetGenerationBatchOrigins(of: id)
        let evidence = sessions.first { $0.id == id }?.approvalEvidence ?? []
        sessions.removeAll { $0.id == id }
        if !evidence.isEmpty, !sessions.isEmpty {
            sessions[0].approvalEvidence = (sessions[0].approvalEvidence ?? []) + evidence
        }
        hostTurnReferences = hostTurnReferences.filter {
            $0.value.chatSessionID != id
        }
        composerStates.removeValue(forKey: id)
        if deletingActive {
            currentTask?.cancel()
            abandonSessionDialog()
            abandonSpendApproval()
            currentSessionId = sessions.first(where: { $0.isOpen })?.id
            messages = currentSessionId
                .flatMap { id in sessions.first { $0.id == id }?.messages }
                ?? []
            if let currentSessionId {
                restoreComposerState(for: currentSessionId)
            }
            isStreaming = false
            rotateRuntime()
        }
        if openSessions.isEmpty { newChat(); return }
        onSessionsChanged?()
    }

    /// `hidden` seeds the agent's first turn without a visible user bubble — for kickoffs the user
    /// never typed (Start production, a pack starter). The model sees it; the transcript does not.
    @discardableResult
    func send(
        text: String,
        mentions: [AgentMention],
        hidden: Bool = false,
        presentation: AgentUserPresentation? = nil,
        allowWhileBlocked: Bool = false,
        runtimeImages: [AgentRuntimeImage] = [],
        taskContext: String? = nil,
        taskActivity: AgentTurnActivity? = nil
    ) -> Bool {
        guard ProcessInfo.processInfo.environment["NGV_DIAGNOSTIC_REPLAY"] == nil else { return false }
        guard !isStreaming else { return false }
        guard allowWhileBlocked || !isComposerBlocked else { return false }
        if let readinessError = runtimeReadinessError {
            streamError = readinessError

            return false
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard prepareWorkingCopyForTurn() else { return false }
        let referencedMentions = AgentMentionContext.referencedMentions(mentions, in: trimmed)
        let mentionHint = referencedMentions.isEmpty
            ? nil
            : AgentMentionContext.hint(referencedMentions, editor: editor)
        let hints = [
            mentionHint,
            taskContext ?? Self.selectionHint(editor: editor),
            Self.mentionPathNote(referencedMentions, editor: editor),
        ].compactMap(\.self)

        // Every next turn carries a postponed approval, also one the app starts itself.
        let deferred = currentSessionId.flatMap { deferredGateContext.removeValue(forKey: $0) } ?? []
        for context in deferred { prepareToolCallsForFollowUp(from: context.origin) }
        let allHints = hints + deferred.map(\.text)
        let contextHint = allHints.isEmpty ? nil : allHints.joined(separator: "\n")

        resolveOrphanToolUses()
        messages.append(AgentMessage(
            role: .user, blocks: [.text(trimmed)],
            mentions: referencedMentions, contextHint: contextHint, hidden: hidden,
            userPresentation: presentation, attachedImages: runtimeImages
        ))
        if !hidden || presentation != nil { recordUserDirection() }
        checkpointCurrentSession()
        streamError = nil
        kickOffRuntimeTurn(taskActivity: taskActivity ?? AgentTurnActivity.workOrder(presentation))
        return true
    }

    @discardableResult
    func sendWorkOrder(_ function: PendingFunction, direction: String, mentions: [AgentMention]) -> Bool {
        if let reason = workOrderStateBlockReason { workOrderRefusal = reason; return false }
        workOrderRefusal = nil
        if let replyID = function.replyToMessageID {
            guard messages.contains(where: { $0.id == replyID && $0.role == .assistant }) else { return false }
        }
        let note = direction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : direction
        guard !function.requiresDirection || Self.hasWorkOrderDirection(note, mentions: mentions) else { return false }
        let presentation = AgentUserPresentation(
            choiceRecord: AgentChoiceRecord(selections: [.init(label: "Task", values: [function.title])]
                + (function.phase.map { [.init(label: "Phase", values: [$0])] } ?? []),
                attachmentNames: mentions.map(\.displayName), confirmed: true, decisionContextVersion: 1),
            typedText: note.isEmpty ? nil : note
        )
        let prompt: String
        if let replyID = function.replyToMessageID,
           let index = messages.firstIndex(where: { $0.id == replyID }) {
            // An interrupted answer is not part of the agent's context, so it is not quoted either; nor is a later turn.
            let end = messages[(index + 1)...].firstIndex(where: AgentTranscriptProjection.beginsTurn) ?? messages.endIndex
            let question = messages[index..<end].filter { $0.role == .assistant && !$0.isIncompleteAPIResponse }
                .flatMap(\.blocks).compactMap { block -> String? in
                    if case .text(let text) = block { return text }
                    return nil
                }.joined(separator: "\n")
            prompt = function.prompt + "\nAgent message being answered:\n" + question
        } else {
            prompt = function.prompt
        }
        let accepted = send(text: function.phase != nil && !note.isEmpty
                ? prompt + "\n\nUser direction (verbatim):\n" + note + "\nEnd of user direction."
                : Self.composedFunctionMessage(prompt: prompt, note: note),
            mentions: mentions, hidden: true, presentation: presentation, taskContext: function.originContext,
            taskActivity: .init(title: function.title, phase: function.phase,
                mediaOrganizationScope: function.mediaOrganizationScope, captionRevisionScope: function.captionRevisionScope))
        if !accepted { workOrderRefusal = sendRefusalReason }
        return accepted
    }

    var currentTaskPhase: String? {
        currentTaskActivity?.phase
    }

    var currentTaskActivity: AgentTurnActivity? {
        guard isStreaming, activitySessionID == currentSessionId else { return nil }
        return activityTask
    }

    /// `taskActivity` names the phase a control turn works on, so Production shows that phase as running.
    @discardableResult
    func send(controlTurn: AgentControlTurn, taskActivity: AgentTurnActivity? = nil) -> Bool {
        if let reason = workOrderStateBlockReason { workOrderRefusal = reason; return false }
        workOrderRefusal = nil
        let accepted = send(
            text: controlTurn.command,
            mentions: [],
            hidden: true,
            presentation: controlTurn.presentation,
            taskActivity: taskActivity
        )
        if !accepted { workOrderRefusal = sendRefusalReason }
        return accepted
    }

    private func prepareWorkingCopyForTurn() -> Bool {
        guard let key = editor?.openWorkingCopyKey else { return true }
        do {
            try ProjectWorkingCopy.markDirty(key: key)
            return true
        } catch {
            streamError = .upstream(error.localizedDescription)
            return false
        }
    }

    private func checkpointCurrentSession() {
        syncMessagesIntoCurrentSession()
        onSessionsChanged?()
    }

    /// Grounds scoped prose ("make this warmer") in the user's current selection — the app tells the
    /// agent what "this" is, instead of the agent guessing (docs/UI_UX_CONCEPT.md §4).
    private static func selectionHint(editor: EditorViewModel?) -> String? {
        guard let editor else { return nil }
        let context = AgentTaskSelectionContext.capture(editor: editor)
        guard context.target != nil else { return nil }
        return context.hint(frozenTask: false)
    }

    func cancel() {
        // Gate approval remains open because its tool call has already returned.
        abandonSpendApproval()
        if let runtimeGenerationID { hostTurnReferences.removeValue(forKey: runtimeGenerationID) }
        let wasStreaming = isStreaming
        stoppedAgent = wasStreaming
        if wasStreaming { markStoppedTurn() }
        if let currentSessionId {
            runtimeAdapter?.cancel(sessionID: currentSessionId)
            // A provider process calls tools outside this task, so its waits end here.
            editor?.pipelinePhaseRunCoordinator.releaseWaits(owner: currentSessionId)
        }
        currentTask?.cancel()
        currentTask = nil
        runtimeAdapter = nil
        runtimeGenerationID = nil
        runtimeSessionID = nil
        runtimeContextSignature = nil
        isStreaming = false
        if wasStreaming {
            syncMessagesIntoCurrentSession()
            onSessionsChanged?()
        }
    }

    /// A stopped turn has no result, whatever the backend: its partial answer is marked, and a turn that was
    /// stopped between a tool and the next answer gets a marker of its own, because its earlier calls are complete.
    private func markStoppedTurn() {
        guard let last = messages.last else { return }
        if last.role == .assistant { markInterruptedAnswer(); return }
        guard !last.blocks.isEmpty, last.blocks.allSatisfy({ if case .toolResult = $0 { return true }; return false }) else { return }
        var stopped = AgentMessage(role: .assistant, blocks: [])
        stopped.isIncompleteAPIResponse = true
        messages.append(stopped)
    }

    private func markInterruptedAnswer() {
        guard let index = messages.indices.last, messages[index].role == .assistant else { return }
        messages[index].isIncompleteAPIResponse = true
    }

    // MARK: - Host-owned runtime

    private func requireClaudeAuthentication(for sessionId: UUID?) {
        guard currentSessionId == sessionId else { return }
        let status = ClaudeCodeLocator.Status(
            executableURL: claudeStatus?.executableURL,
            version: claudeStatus?.version,
            isAuthenticated: false
        )
        claudeStatusGeneration &+= 1
        claudeStatus = status
        isCheckingClaude = false
        streamError = .authenticationRequired
        runtimeContextSignature = nil
        NotificationCenter.default.post(name: .claudeCodeStatusChanged, object: status)
    }

    /// Persist `claude`'s confirmed session id onto its chat so a later tab switch / reload can resume it.
    private func storeClaudeSessionId(_ sid: String, for sessionId: UUID?) {
        guard let sessionId,
              let idx = sessions.firstIndex(where: { $0.id == sessionId }),
              sessions[idx].claudeSessionId != sid else { return }
        sessions[idx].claudeSessionId = sid
    }

    /// `claude` reported this chat's `--resume` id as unknown: forget it so the next send starts fresh,
    /// and drop the failed runtime if it's still the active one so the rebuild omits `--resume`.
    private func clearClaudeSessionId(for sessionId: UUID?) {
        guard let sessionId, let idx = sessions.firstIndex(where: { $0.id == sessionId }) else { return }
        sessions[idx].claudeSessionId = nil
        if currentSessionId == sessionId { runtimeContextSignature = nil }

    }

    /// The on-disk path of each mentioned library asset, so the runtime agent (which has native Read over
    /// the project) can open a NON-image attachment (audio/video/document) it wasn't handed inline.
    private static func mentionPathNote(_ mentions: [AgentMention], editor: EditorViewModel?) -> String? {
        guard let editor else { return nil }
        let lines: [String] = mentions.compactMap { mention in
            guard let ref = mention.mediaRef,
                  let asset = editor.mediaAssets.first(where: { $0.id == ref }) else { return nil }
            return "@\(mention.displayName) → \(asset.url.path)"
        }
        guard !lines.isEmpty else { return nil }
        return "Attached files live in content-addressed project storage. Its path basename is an "
            + "opaque internal hash, never a title or filename. Read a non-image attachment at: "
            + lines.joined(separator: "; ") + ". Use the fileName metadata above for its original name."
    }

    private func configuredPluginDirectories() -> [URL] {
        #if DEBUG
        guard let path = UserDefaults.standard.string(forKey: "claudeRuntimePluginDir"), !path.isEmpty else {
            return []
        }
        return [URL(fileURLWithPath: path)]
        #else
        return []
        #endif
    }

    private func configuredProviderExtensions(
        pluginDirectories: [URL],
        externalMCPServers: [String: String]
    ) -> Set<String> {
        guard backend == .claudeCode else { return [] }
        return Set(
            pluginDirectories.map { "claude-code-plugin:\($0.lastPathComponent)" }
                + externalMCPServers.keys.map { "mcp:\($0)" }
        )
    }

    private func runtimeHostContext() async throws -> AgentRuntimeHostContext {
        if let runtimeHostContextOverride {
            return try runtimeHostContextOverride()
        }
        let language = AgentInterfaceLanguage.current
        guard let editor,
              let workingRoot = editor.workingRoot else {
            if editor?.declaredPluginName != nil || editor?.declaredProductionContract != nil {
                throw ToolError("The format-pack project context is unavailable. Reopen the project.")
            }
            return .hostOwned(interfaceLanguage: language, tools: toolExecutor == nil ? [] : ToolDefinitions.all)
        }
        let resolved: PipelineAgentHarness.RuntimeContext
        var knowledgeRevision: ProductionKnowledgeRevisionV1?
        if let dataRoot = DataRootResolver.dataRoot(of: workingRoot) {
            knowledgeRevision = try PipelineProductionKnowledgeContext.revision(dataRoot: dataRoot)
            let timeline = editor.timeline
            let resolver = editor.mediaResolver.snapshot()
            var videoModel = editor.projectModelPreferences.shotVideoModelID
            let prepared: PipelineProductionRuntimeContext.Prepared?
            if editor.usesProductionPlanningV2 {
                let sessionID = currentSessionId
                let context: PipelineProductionAssemblyWriter.Context
                do { context = try PipelineProductionAssemblyWriter.Context(editor: editor) }
                catch { throw ToolError("The production project context is unavailable. Reopen the project before continuing.") }
                var latest: PipelineProductionRuntimeContext.Prepared
                var preparedModel: String?
                // A model preference changed meanwhile asks for the profiles of the current model.
                repeat {
                    let model = videoModel
                    let preparation = Task.detached(priority: .userInitiated) {
                        try PipelineProductionRuntimeContext.prepare(dataRoot: dataRoot,
                            declaration: context.declaration, videoModel: model, timeline: timeline, resolver: resolver)
                    }
                    latest = try await withTaskCancellationHandler {
                        try await preparation.value
                    } onCancel: { preparation.cancel() }
                    try Task.checkCancellation()
                    guard currentSessionId == sessionID, self.editor === editor else {
                        throw ToolError("The agent session changed while its production context was being prepared.")
                    }
                    do { try context.requireCurrent(editor: editor) }
                    catch { throw ToolError("The project or timeline changed while its production context was being prepared. Continue from the current phase.") }
                    preparedModel = model
                    videoModel = editor.projectModelPreferences.shotVideoModelID
                } while preparedModel != videoModel
                prepared = latest
            } else { prepared = nil }
            resolved = try editor.pipelineAgentHarness.runtimeContext(
                dataRoot: dataRoot,
                declaredBinding: editor.declaredPluginBinding,
                declaredProductionContract: editor.declaredProductionContract,
                videoModel: videoModel,
                timeline: timeline,
                resolver: resolver,
                preparedProduction: prepared
            )
        } else {
            let packID = try ProjectPackGate.requireLiveMutation(
                projectURL: workingRoot,
                declaredPack: editor.declaredPluginName,
                declaredBinding: editor.declaredPluginBinding,
                declaredProductionContract: editor.declaredProductionContract
            )
            resolved = .init(packID: packID, currentPhase: nil, instructions: nil)
        }
        let pack: AgentRuntimePackContext?
        if let packID = resolved.packID {
            guard let binding = editor.declaredPluginBinding,
                  binding.id == packID else {
                throw ToolError("The trusted format-pack declaration is unavailable. Reopen the project.")
            }
            pack = .init(
                id: binding.id,
                version: binding.version,
                projectSchema: binding.projectSchema,
                currentPhase: resolved.currentPhase
            )
        } else {
            pack = nil
        }
        return .hostOwned(
            interfaceLanguage: language,
            knowledgeRevision: knowledgeRevision,
            pack: pack,
            phaseInstructions: resolved.instructions
        )
    }

    private func configuredRuntime(
        sessionID: UUID,
        hostContext: AgentRuntimeHostContext
    ) throws -> any AgentRuntimeAdapter {
        let pluginDirectories = backend == .claudeCode ? configuredPluginDirectories() : []
        let externalMCPServers = backend == .claudeCode
            ? ClaudeCodeRuntime.externalMcpServers()
            : [:]
        let providerExtensions = configuredProviderExtensions(
            pluginDirectories: pluginDirectories,
            externalMCPServers: externalMCPServers
        )
        let providerConfiguration: String
        switch backend {
        case .anthropicAPI:
            let selected = effectiveModel
            providerConfiguration = [
                selected?.id ?? "",
                String(selected?.supportsAdaptiveThinking ?? false),
                String(selected?.supportsHighEffort ?? false),
                String(selected?.maxOutputTokens ?? 0),
                String(selected?.supportsToolSearch ?? false),
                String(apiKeyGeneration),
            ].joined(separator: ":")
        case .codexAppServer:
            providerConfiguration = CodexAppServerContract.cliVersion
        case .claudeCode:
            let executable = [claudeStatus?.executableURL?.path ?? "", claudeStatus?.version ?? ""]
            providerConfiguration = ([claudeCodeModel.rawValue] + executable + externalMCPServers.keys.sorted().map {
                "\($0)=\(externalMCPServers[$0] ?? "")"
            }).joined(separator: ",")
        }
        let signature = [
            backend.runtimeID.rawValue,
            providerConfiguration,
            sessionID.uuidString,
            hostContext.systemInstructions,
            hostContext.toolSchemas.map(\.name).sorted().joined(separator: ","),
            editor?.workingRoot?.standardizedFileURL.path ?? "",
            pluginDirectories.map { $0.standardizedFileURL.path }.joined(separator: ","),
            providerExtensions.sorted().joined(separator: ","),
        ].joined(separator: "\u{1F}")
        if let runtimeAdapter,
           runtimeSessionID == sessionID,
           runtimeContextSignature == signature {
            return runtimeAdapter
        }
        rotateRuntime()
        let adapter: any AgentRuntimeAdapter
        if let injected = runtimeAdapterFactory?(backend) {
            adapter = injected
        } else {
            switch backend {
            case .claudeCode:
                adapter = ClaudeCodeRuntimeAdapter()
            case .anthropicAPI:
                guard let client = selectClient() else {
                    throw AgentRuntimeContractError.sessionNotStarted
                }
                adapter = AnthropicRuntimeAdapter(client: client)
            case .codexAppServer:
                adapter = CodexAppServerRuntimeAdapter()
            }
        }
        let providerSessionID: String?
        switch backend {
        case .claudeCode:
            providerSessionID = sessions.first { $0.id == sessionID }?.claudeSessionId
        case .codexAppServer:
            providerSessionID = nil
        case .anthropicAPI:
            providerSessionID = nil
        }
        let generationID = UUID()
        let projectID = projectGenerationID
        let runtimeBackendID = adapter.descriptor.identity.backendID
        var request = AgentRuntimeSessionRequest(
            sessionID: sessionID,
            runtimeGenerationID: generationID,
            providerSessionID: providerSessionID,
            priorMessages: messages,
            hostContext: hostContext,
            workingDirectory: editor?.workingRoot,
            pluginDirectories: pluginDirectories,
            providerExtensions: providerExtensions,
            mcpPort: Int(MCPService.port),
            executeTool: { [weak self] id, name, inputJSON in
                guard let self,
                      self.currentSessionId == sessionID,
                      self.runtimeGenerationID == generationID,
                      self.projectGenerationID == projectID,
                      self.backend.runtimeID == runtimeBackendID else {
                    return .error("The originating chat session is no longer active.")
                }
                guard let executor = self.toolExecutor else {
                    return .error("Tool executor unavailable.")
                }
                return await executor.execute(
                    name: name,
                    args: Self.parseJSONObject(inputJSON),
                    origin: .inAppChat(sessionID: sessionID),
                    toolUseID: id
                )
            }
        )
        if backend == .claudeCode {
            request.providerVersion = claudeStatus?.version
            request.providerModel = claudeCodeModel.rawValue
        }
        if providerSessionID != nil || messages.dropLast().isEmpty == false {
            try adapter.resume(request)
        } else {
            try adapter.start(request)
        }
        runtimeAdapter = adapter
        runtimeSessionID = sessionID
        runtimeGenerationID = generationID
        runtimeContextSignature = signature
        return adapter
    }

    private func rotateRuntime() {
        if let runtimeGenerationID { hostTurnReferences.removeValue(forKey: runtimeGenerationID) }
        if let runtimeSessionID {
            runtimeAdapter?.end(sessionID: runtimeSessionID)
        }
        runtimeAdapter = nil
        runtimeSessionID = nil
        runtimeGenerationID = nil
        runtimeContextSignature = nil
    }

    private func applyRuntimeEvent(
        _ event: AgentRuntimeEvent,
        sessionID: UUID,
        messageIDs: inout [String: UUID],
        defaultAssistantID: inout UUID?
    ) {
        switch event {
        case .providerSessionStarted(let providerID):
            switch backend {
            case .claudeCode, .anthropicAPI:
                storeClaudeSessionId(providerID, for: sessionID)
            case .codexAppServer:
                break
            }
        case .providerSessionInvalidated:
            switch backend {
            case .claudeCode, .anthropicAPI:
                clearClaudeSessionId(for: sessionID)
            case .codexAppServer:
                runtimeContextSignature = nil
            }
        case .modelReported(let modelID):
            updateModelRecord(sessionID: sessionID) { $0.report(modelID) }
        case .lifeSign:
            recordLifeSign()
        case .providerRequest(let prefixDigest):
            // Every request answers with its own assistant message, also after a paused turn.
            pendingProviderPrefixDigest = prefixDigest
            defaultAssistantID = nil
        case .text(let messageID, let value, _):
            recordActivity("Receiving agent response")
            let id = assistantID(
                providerMessageID: messageID,
                messageIDs: &messageIDs,
                defaultAssistantID: &defaultAssistantID
            )
            appendTextDelta(value, toAssistant: id)
        case .thinking(let messageID, let block):
            let id = assistantID(
                providerMessageID: messageID,
                messageIDs: &messageIDs,
                defaultAssistantID: &defaultAssistantID
            )
            if let index = assistantMessageIndex(id: id) {
                messages[index].blocks.append(.thinking(block))
            }
        case .serverTool(let messageID, let block):
            let id = assistantID(
                providerMessageID: messageID,
                messageIDs: &messageIDs,
                defaultAssistantID: &defaultAssistantID
            )
            if let index = assistantMessageIndex(id: id) {
                messages[index].blocks.append(.serverTool(block))
            }
        case .toolCall(let messageID, let id, let name, let inputJSON):
            recordToolActivity(id: id, tool: name, inputJSON: inputJSON)
            let assistantID = assistantID(
                providerMessageID: messageID,
                messageIDs: &messageIDs,
                defaultAssistantID: &defaultAssistantID
            )
            appendToolUse(id: id, name: name, inputJSON: inputJSON, toAssistant: assistantID)
        case .toolStarted(let id):
            startToolActivity(id: id)
        case .toolResult(let id, let content, let isError):
            if let call = activityEvents.last(where: { $0.callID == id && !$0.rejected }), let tool = call.operation {
                completeToolActivity(id: id, tool: tool, failed: isError, continuesTurn: !isComposerBlocked,
                    detail: isError ? content.compactMap { if case .text(let text) = $0 { return text }; return nil }
                        .joined(separator: "\n") : nil)
            }
            let block = AgentContentBlock.toolResult(
                toolUseId: id,
                content: content,
                isError: isError
            )
            if messages.last?.role == .user,
               messages.last?.userPresentation == nil,
               messages.last?.blocks.isEmpty == false,
               messages.last?.blocks.allSatisfy({
                   if case .toolResult = $0 { return true }
                   return false
               }) == true {
                messages[messages.count - 1].blocks.append(block)
            } else {
                messages.append(.init(role: .user, blocks: [block]))
            }
            defaultAssistantID = nil
        case .usage(let usage):
            lastRuntimeUsage = lastRuntimeUsage?.merging(usage) ?? usage
        case .error(let failure):
            markInterruptedAnswer()
            if failure.kind == .authenticationRequired {
                switch backend {
                case .claudeCode:
                    requireClaudeAuthentication(for: sessionID)
                case .codexAppServer:
                    streamError = .upstream(failure.message)
                    runtimeContextSignature = nil
                case .anthropicAPI:
                    streamError = .upstream(failure.message)
                }
            } else {
                streamError = .upstream(failure.message)
            }
        case .terminal(let outcome):
            if outcome != .completed(.endTurn), outcome != .completed(.toolUse) { markInterruptedAnswer() }
            if outcome == .completed(.refusal) {
                streamError = .upstream(Self.refusalMessage)
            }
        }
    }

    static let refusalMessage =
        "Claude declined this request. Rephrase it, or choose another model and send it again."

    private func assistantID(
        providerMessageID: String?,
        messageIDs: inout [String: UUID],
        defaultAssistantID: inout UUID?
    ) -> UUID {
        if let providerMessageID, let existing = messageIDs[providerMessageID] {
            return existing
        }
        if providerMessageID == nil, let defaultAssistantID {
            return defaultAssistantID
        }
        var message = AgentMessage(role: .assistant, blocks: [])
        message.providerPrefixDigest = pendingProviderPrefixDigest
        pendingProviderPrefixDigest = nil
        messages.append(message)
        if let providerMessageID {
            messageIDs[providerMessageID] = message.id
        } else {
            defaultAssistantID = message.id
        }
        return message.id
    }

    private func kickOffRuntimeTurn(taskActivity: AgentTurnActivity?) {
        currentTask?.cancel()
        lastRuntimeUsage = nil
        activityStartedAt = Date()
        activityLastEventAt = nil
        activitySessionID = currentSessionId
        activityEvents = [.init(at: activityStartedAt ?? Date(), label: "Agent request started")]
        activityBaselineMessageID = messages.last?.id
        activityTask = taskActivity
        stoppedAgent = false
        activityLifeSignAt = nil
        agentIsUnresponsive = false
        endedTurnFailure = nil
        activeModelRecordID = nil
        runningHostTools = runningHostTools.filter { $0.value != currentSessionId }
        isStreaming = true
        watchAgentResponds()
        let boundSessionID = currentSessionId
        pendingProviderPrefixDigest = nil
        currentTask = Task { [weak self] in
            var completedNormally = false
            await self?.runRuntimeTurn(sessionID: boundSessionID, didComplete: { completedNormally = true })
            guard !Task.isCancelled,
                  let self,
                  self.currentSessionId == boundSessionID else { return }
            self.isStreaming = false
            self.syncMessagesIntoCurrentSession()
            self.onSessionsChanged?()
            if completedNormally, self.streamError == nil, let editor = self.editor {
                editor.renderReviewRun.startIfCovered(editor: editor)
            }
        }
    }

    private func runRuntimeTurn(sessionID: UUID?, didComplete: @MainActor () -> Void = {}) async {
        guard let sessionID, currentSessionId == sessionID else { return }
        let hostContext: AgentRuntimeHostContext
        do {
            hostContext = try await runtimeHostContext()
        } catch {
            guard !Task.isCancelled, currentSessionId == sessionID else { return }
            streamError = .upstream(error.localizedDescription)
            return
        }
        if backend == .anthropicAPI, runtimeAdapterFactory == nil, effectiveModel == nil {
            await refreshModelCatalog()
            guard effectiveModel != nil else {
                streamError = .upstream(
                    "Couldn't load the Claude model list. Check the connection and the API key, then try again."
                )
                return
            }
        }
        guard currentSessionId == sessionID else { return }
        let toolSearch = backend == .anthropicAPI && effectiveModel?.supportsToolSearch == true
        let pinnedTools = freezeToolSearchPinnedTools(sessionID: sessionID, toolSearch: toolSearch)
        let runtimeMessages = await runtimeMessages(hostContext: hostContext, toolSearch: toolSearch)
        guard !Task.isCancelled,
              currentSessionId == sessionID,
              let inputMessage = messages.last,
              inputMessage.role == .user,
              let currentMessage = runtimeMessages.last else { return }
        let adapter: any AgentRuntimeAdapter
        do {
            adapter = try configuredRuntime(
                sessionID: sessionID,
                hostContext: hostContext
            )
        } catch {
            streamError = .upstream(error.localizedDescription)
            return
        }
        let turnID = UUID()
        guard let runtimeGenerationID else {
            streamError = .upstream("The agent runtime has no execution identity.")
            return
        }
        hostTurnReferences[runtimeGenerationID] = AgentHostTurnReference(
            projectGenerationID: projectGenerationID,
            chatSessionID: sessionID,
            runtimeGenerationID: runtimeGenerationID,
            logicalTurnID: turnID,
            inputMessageID: inputMessage.id
        )
        defer {
            if Task.isCancelled, hostTurnReferences[runtimeGenerationID]?.logicalTurnID == turnID {
                hostTurnReferences.removeValue(forKey: runtimeGenerationID)
                adapter.cancel(sessionID: sessionID)
            }
        }
        var fence = AgentRuntimeEventFence()
        fence.begin(sessionID: sessionID, turnID: turnID)
        beginModelRecord(inputMessageID: inputMessage.id, sessionID: sessionID)
        do {
            let stream = try adapter.send(.init(
                sessionID: sessionID,
                turnID: turnID,
                messages: runtimeMessages,
                currentMessage: currentMessage,
                toolSearch: toolSearch,
                toolSearchPinnedTools: pinnedTools
            ))
            var messageIDs: [String: UUID] = [:]
            var defaultAssistantID: UUID?
            var usageMeter = AgentRequestUsageMeter()
            var completedNormally = false
            for await envelope in stream {
                guard !Task.isCancelled,
                      currentSessionId == sessionID,
                      fence.accepts(envelope) else { continue }
                if envelope.event != .lifeSign { recordActivity() }
                if envelope.event == .terminal(.completed(.endTurn)) || envelope.event == .terminal(.completed(.toolUse)) {
                    completedNormally = true
                }
                if let finished = usageMeter.observe(envelope.event) {
                    addTokenUsage(finished, sessionID: sessionID)
                }
                applyRuntimeEvent(
                    envelope.event,
                    sessionID: sessionID,
                    messageIDs: &messageIDs,
                    defaultAssistantID: &defaultAssistantID
                )

            }
            if let finished = usageMeter.flush() {
                addTokenUsage(finished, sessionID: sessionID)
            }
            guard fence.receivedTerminal || Task.isCancelled else {
                streamError = .upstream("The agent stopped before the work was finished.")
                return
            }
            if completedNormally, !Task.isCancelled { didComplete() }
        } catch is CancellationError {
            adapter.cancel(sessionID: sessionID)
        } catch {
            streamError = .upstream(error.localizedDescription)
        }
    }

    private func assistantMessageIndex(id: UUID) -> Int? {
        messages.firstIndex { $0.id == id && $0.role == .assistant }
    }

    private func appendTextDelta(_ chunk: String, toAssistant id: UUID) {
        guard let index = assistantMessageIndex(id: id) else { return }
        if case .text(let existing)? = messages[index].blocks.last {
            messages[index].blocks[messages[index].blocks.count - 1] = .text(existing + chunk)
        } else {
            messages[index].blocks.append(.text(chunk))
        }
    }

    private func appendToolUse(id toolUseID: String, name: String, inputJSON: String, toAssistant assistantID: UUID) {
        guard let index = assistantMessageIndex(id: assistantID) else { return }
        messages[index].blocks.append(.toolUse(id: toolUseID, name: name, inputJSON: inputJSON))
    }

    @discardableResult
    func runPendingToolUses(
        assistantID: UUID,
        origin: ToolCallOrigin
    ) async -> Bool {
        guard let assistantIndex = assistantMessageIndex(id: assistantID),
              !messages[assistantIndex].isIncompleteAPIResponse else { return false }
        let toolUses: [(id: String, name: String, input: String)] = messages[assistantIndex].blocks.compactMap {
            if case let .toolUse(id, name, input) = $0 { return (id, name, input) }
            return nil
        }
        guard let executor = toolExecutor else {
            messages.append(AgentMessage(
                role: .user,
                blocks: toolUses.map {
                    .toolResult(
                        toolUseId: $0.id,
                        content: [.text("Tool executor unavailable.")],
                        isError: true
                    )
                }
            ))
            return false
        }
        let alreadyResolved = resolvedToolUseIds(afterAssistantAt: assistantIndex)

        var resultBlocks: [AgentContentBlock] = []
        var turnSuspended = false
        for use in toolUses where !alreadyResolved.contains(use.id) {
            if turnSuspended {
                resultBlocks.append(.toolResult(
                    toolUseId: use.id,
                    content: [.text(AgentToolOutcome.notExecuted)],
                    isError: true
                ))
                continue
            }
            if Task.isCancelled {
                resultBlocks.append(.toolResult(toolUseId: use.id, content: [.text(AgentToolOutcome.cancelled)], isError: true))
                continue
            }
            let result = await executor.execute(
                name: use.name,
                args: Self.parseJSONObject(use.input),
                origin: origin,
                toolUseID: use.id
            )
            resultBlocks.append(.toolResult(toolUseId: use.id, content: result.content, isError: result.isError))
            turnSuspended = result.turnDisposition == .suspendTurn
        }
        if !resultBlocks.isEmpty {
            messages.append(AgentMessage(role: .user, blocks: resultBlocks))
        }
        return turnSuspended
    }

    private func resolvedToolUseIds(afterAssistantAt index: Int) -> Set<String> {
        Self.resolvedToolUseIds(afterAssistantAt: index, in: messages)
    }

    private static func resolvedToolUseIds(
        afterAssistantAt index: Int,
        in messages: [AgentMessage]
    ) -> Set<String> {
        var resolved: Set<String> = []
        var cursor = index + 1
        while cursor < messages.count, messages[cursor].role == .user {
            let message = messages[cursor]
            if message.blocks.isEmpty {
                guard message.userPresentation?.hostStateRecord != nil else { break }
            } else {
                guard message.blocks.allSatisfy({
                    if case .toolResult = $0 { return true }
                    return false
                }) else { break }
                for block in message.blocks {
                    if case let .toolResult(id, _, _) = block {
                        resolved.insert(id)
                    }
                }
            }
            cursor += 1
        }
        return resolved
    }

    private func resolveOrphanToolUses(reason: String = AgentToolOutcome.cancelled) {
        var i = 0
        while i < messages.count {
            defer { i += 1 }
            guard messages[i].role == .assistant,
                  !messages[i].isIncompleteAPIResponse else { continue }
            let toolUseIds: [String] = messages[i].blocks.compactMap {
                if case let .toolUse(id, _, _) = $0 { return id }
                return nil
            }
            guard !toolUseIds.isEmpty else { continue }

            let next = i + 1
            let resolved = Self.resolvedToolUseIds(
                afterAssistantAt: i,
                in: messages
            )

            let orphans = toolUseIds.filter { !resolved.contains($0) }
            guard !orphans.isEmpty else { continue }

            let synthetic: [AgentContentBlock] = orphans.map {
                .toolResult(toolUseId: $0, content: [.text(reason)], isError: true)
            }
            if let resultIndex = Self.firstToolResultMessageIndex(
                afterAssistantAt: i,
                in: messages
            ) {
                messages[resultIndex].blocks.insert(contentsOf: synthetic, at: 0)
            } else {
                messages.insert(AgentMessage(role: .user, blocks: synthetic), at: next)
            }
        }
    }

    private static func firstToolResultMessageIndex(
        afterAssistantAt index: Int,
        in messages: [AgentMessage]
    ) -> Int? {
        var cursor = index + 1
        while cursor < messages.count, messages[cursor].role == .user {
            let message = messages[cursor]
            if message.blocks.isEmpty {
                guard message.userPresentation?.hostStateRecord != nil else { return nil }
            } else if message.blocks.allSatisfy({
                if case .toolResult = $0 { return true }
                return false
            }) {
                return cursor
            } else {
                return nil
            }
            cursor += 1
        }
        return nil
    }

    private static func parseJSONObject(_ json: String) -> [String: Any] {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    private func clearSavedDecision(id: String?) {
        guard !isRestoringComposer, let id,
              let owner = dialogOrigins[id]?.chatSessionID ?? currentSessionId,
              let index = sessions.firstIndex(where: { $0.id == owner }),
              sessions[index].decision?.dialog.id == id else { return }
        sessions[index].decision = nil
        sessions[index].updatedAt = Date()
        if let onDraftChanged { onDraftChanged() } else { onSessionsChanged?() }
    }

    private func persistDecisionDraft() {
        // The saved question keeps its images while the card withholds them.
        guard !isRestoringComposer, withheldImages == nil, let dialog = pendingDialog,
              let origin = dialogOrigins[dialog.id],
              let owner = origin.chatSessionID ?? currentSessionId,
              let index = sessions.firstIndex(where: { $0.id == owner }) else { return }
        let activity = dialogActivities[dialog.id]
        let decision = ChatSessionDecision(dialog: dialog, origin: origin,
            draft: dialogDraft, selections: dialogChoiceSelections, intakeKey: activeIntakeDraftKey,
            taskTitle: activity?.title, taskPhase: activity?.phase)
        guard decision.belongs(to: owner), sessions[index].decision != decision else { return }
        sessions[index].decision = decision
        sessions[index].updatedAt = Date()
        if let onDraftChanged { onDraftChanged() } else { onSessionsChanged?() }
    }

    private func restoreDecision(for id: UUID) {
        guard pendingDialog == nil,
              let saved = sessions.first(where: { $0.id == id })?.decision,
              saved.belongs(to: id), [.chatClarification, .mediaOrganization, .captionRevision, .modelChoice, .storyDecision].contains(saved.dialog.purpose) else { return }
        let wasRestoring = isRestoringComposer
        isRestoringComposer = true
        defer { isRestoringComposer = wasRestoring }
        dialogOrigins[saved.dialog.id] = saved.origin
        if let plan = saved.dialog.mediaOrganization {
            dialogActivities[saved.dialog.id] = .init(title: "Organize media", phase: nil, mediaOrganizationScope: plan.scope)
        }
        if let plan = saved.dialog.captionRevision {
            dialogActivities[saved.dialog.id] = .init(title: "Revise captions", phase: nil, captionRevisionScope: plan.scope)
        }
        if dialogActivities[saved.dialog.id] == nil, let phase = saved.taskPhase {
            dialogActivities[saved.dialog.id] = .init(title: saved.taskTitle ?? String(localized: "Continue production"), phase: phase)
        }
        restoredWithoutTask = dialogActivities[saved.dialog.id] == nil ? saved.dialog.id : nil
        dialogSubmissionError = nil
        suspendToolCalls(from: saved.origin)
        let worded = saved.dialog.withHostWording
        let restored = editor.map { $0.pipelineAgentHarness.numberedScenePlanDialog(worded, editor: $0) } ?? worded
        let imageEditor = restored.showsImages ? editor : nil
        pendingDialog = imageEditor == nil ? restored : restored.withholdingImages(intro: String(localized: "Checking these images…"))
        dialogDraft = saved.draft
        dialogChoiceSelections = saved.selections
        if let imageEditor { checkRestoredImages(of: restored, editor: imageEditor) }
        // The workflow contract may still be loading, so the Treatment tab opens directly.
        if restored.workflowDecision == .treatmentVariant { editor?.revealCockpit(.treatment) }
    }

    private func persistComposerDraft() {
        guard !isRestoringComposer, let id = currentSessionId,
              let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let value = ChatSessionDraft(text: draft, mentions: mentions, task: pendingFunction)
        let saved = value.isEmpty ? nil : value
        guard sessions[index].draft != saved else { return }
        sessions[index].draft = saved
        sessions[index].updatedAt = Date()
        if let onDraftChanged { onDraftChanged() } else { onSessionsChanged?() }
    }

    private func saveComposerState() {
        guard let id = currentSessionId else { return }
        composerStates[id] = ComposerState(
            draft: draft,
            mentions: mentions,
            pendingFunction: pendingFunction,
            height: composerHeight,
            wantsFocus: composerWantsFocus
        )
        guard let idx = sessions.firstIndex(where: { $0.id == id }),
              sessions[idx].messages.isEmpty,
              sessions[idx].title == "New chat" else { return }
        let titleSource = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !titleSource.isEmpty {
            sessions[idx].title = Self.conversationTitle(from: titleSource)
        }
    }

    private func restoreComposerState(for id: UUID) {
        let wasRestoring = isRestoringComposer
        isRestoringComposer = true
        defer { isRestoringComposer = wasRestoring }
        guard let state = composerStates[id] else {
            let saved = sessions.first { $0.id == id }?.draft
            draft = saved?.text ?? ""
            mentions = saved?.mentions ?? []
            pendingFunction = saved?.task
            composerHeight = Self.preferredComposerHeight
            composerWantsFocus = false
            return
        }
        draft = state.draft
        mentions = state.mentions
        pendingFunction = state.pendingFunction
        composerHeight = state.height
        composerWantsFocus = state.wantsFocus
    }

    private func composerStateIsEmpty(for id: UUID) -> Bool {
        guard let state = composerStates[id] else { return true }
        return state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && state.mentions.isEmpty
            && state.pendingFunction == nil
    }

    private func syncMessagesIntoCurrentSession() {
        guard let id = currentSessionId,
              let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].messages = messages
        sessions[idx].updatedAt = Date()
        // Title from the first message the user actually typed — never a hidden kickoff (that would
        // put the behind-the-scenes prompt on the tab/history).
        if sessions[idx].title == "New chat",
           let first = messages.first(where: {
               $0.role == .user && !$0.hidden
                   && ($0.userPresentation == nil || $0.userPresentation?.typedText?.isEmpty == false)
           }) {
            sessions[idx].title = Self.title(from: first)
        }
    }

    /// Rebuilds the provider history; with a host context, invalidated thinking is left out.
    func runtimeMessages(
        hostContext: AgentRuntimeHostContext? = nil,
        toolSearch: Bool = false
    ) async -> [AgentRuntimeMessage] {
        var entries: [AnthropicReplay.Entry] = []
        for msg in messages {
            if msg.isIncompleteAPIResponse { continue }
            var content = msg.blocks.compactMap(Self.runtimeContent)

            if msg.role == .user, !msg.mentions.isEmpty || msg.contextHint != nil {
                let inlined = await inlineImageBlocks(for: msg.mentions)
                var hint = msg.contextHint ?? AgentMentionContext.hint(msg.mentions, editor: editor)
                if let note = AgentMentionContext.inlineNote(for: inlined) { hint += " " + note }
                content.insert(contentsOf: Self.runtimeImages(from: inlined.blocks).map(AgentRuntimeContent.image), at: 0)
                content.insert(.text("<app-context>\(hint)</app-context>"), at: 0)
            }
            if msg.role == .user {
                content.append(contentsOf: msg.attachedImages.map(AgentRuntimeContent.image))
            }
            guard !content.isEmpty else { continue }
            entries.append(.init(role: msg.role, content: content, recordedPrefixDigest: msg.providerPrefixDigest))
        }
        guard let hostContext else {
            return entries.map { AgentRuntimeMessage(role: $0.role, content: $0.content) }
        }
        return AnthropicReplay.strippingInvalidatedThinking(
            entries,
            system: hostContext.systemInstructions,
            tools: hostContext.toolSchemas,
            toolSearch: toolSearch,
            pinnedTools: Set(sessions.first { $0.id == currentSessionId }?.toolSearchPinnedTools ?? [])
        )
    }

    /// Grows only when the chat enters tool search with calls no search result surfaced.
    private func freezeToolSearchPinnedTools(sessionID: UUID, toolSearch: Bool) -> Set<String> {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return [] }
        let stored = Set(sessions[index].toolSearchPinnedTools ?? [])
        guard toolSearch else { return stored }
        let pinned = stored.union(AnthropicToolSearch.toolsUsedBeforeSurfacing(messages))
        if sessions[index].toolSearchPinnedTools == nil || pinned != stored {
            sessions[index].toolSearchPinnedTools = pinned.sorted()
        }
        return pinned
    }

    private func inlineImageBlocks(for mentions: [AgentMention]) async -> AgentMentionContext.InlinedMentions {
        var out = AgentMentionContext.InlinedMentions()
        guard let editor else {
            for mention in mentions where mention.type == .image {
                if let mediaRef = mention.mediaRef { out.failures[mediaRef] = "editor unavailable" }
            }
            return out
        }
        // Resolve mention -> URL on the main actor, then encode off it.
        var pending: [(mediaRef: String, url: URL)] = []
        for mention in mentions where mention.type == .image {
            guard let mediaRef = mention.mediaRef else { continue }
            guard let asset = editor.mediaAssets.first(where: { $0.id == mediaRef }) else {
                out.failures[mediaRef] = "asset not in media library"
                continue
            }
            pending.append((mediaRef, asset.url))
        }
        let jobs = pending
        let encoded = await Task.detached(priority: .userInitiated) {
            jobs.map { job in
                (job.mediaRef, ImageEncoder.encode(url: job.url).map { ($0.mime, $0.data.base64EncodedString()) })
            }
        }.value
        for (mediaRef, result) in encoded {
            guard let (mime, base64) = result else {
                out.failures[mediaRef] = "could not read or decode image file"
                continue
            }
            out.blocks.append([
                "type": "image",
                "source": ["type": "base64", "media_type": mime, "data": base64],
            ])
            out.inlinedIds.insert(mediaRef)
        }
        return out
    }

    static func runtimeContent(_ block: AgentContentBlock) -> AgentRuntimeContent? {

        switch block {
        case .thinking(let block):
            return .thinking(block)
        case .serverTool(let block):
            return .serverTool(block)
        case .text(let s):
            guard !s.isEmpty else { return nil }
            return .text(s)
        case .toolUse(let id, let name, let inputJSON):
            return .toolUse(id: id, name: name, inputJSON: inputJSON)
        case .toolResult(let toolUseId, let content, let isError):
            return .toolResult(id: toolUseId, content: content, isError: isError)
        }
    }

    /// Only the API replays history; stateful runtimes see the current message, so it must carry them.
    static func followUpImages(
        _ images: [AgentRuntimeImage],
        backend: AgentBackend,
        in messages: [AgentMessage]
    ) -> [AgentRuntimeImage] {
        backend == .anthropicAPI ? imagesMissingFromToolResults(images, in: messages) : images
    }

    /// The replaced tool result already carries these images; repeating them would persist twice.
    static func imagesMissingFromToolResults(
        _ images: [AgentRuntimeImage],
        in messages: [AgentMessage]
    ) -> [AgentRuntimeImage] {
        var carried: Set<String> = []
        for message in messages {
            for block in message.blocks {
                guard case .toolResult(_, let content, _) = block else { continue }
                for item in content {
                    if case .image(let base64, _) = item { carried.insert(base64) }
                }
            }
        }
        return images.filter { !carried.contains($0.base64) }
    }

    private static func runtimeImages(from blocks: [[String: Any]]) -> [AgentRuntimeImage] {
        blocks.compactMap { block in
            guard block["type"] as? String == "image",
                  let source = block["source"] as? [String: Any],
                  source["type"] as? String == "base64",
                  let mediaType = source["media_type"] as? String,
                  let base64 = source["data"] as? String else { return nil }
            return AgentRuntimeImage(mediaType: mediaType, base64: base64)
        }
    }

    private static func title(from message: AgentMessage) -> String {
        if let presentation = message.userPresentation {
            if let typed = presentation.typedText?.trimmingCharacters(in: .whitespacesAndNewlines),
               !typed.isEmpty {
                return conversationTitle(from: typed)
            }
            if let summary = presentation.choiceRecord?.summary, !summary.isEmpty {
                return conversationTitle(from: summary)
            }
            return "New chat"
        }
        for block in message.blocks {
            if case let .text(s) = block {
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return conversationTitle(from: trimmed) }
            }
        }
        return "New chat"
    }

    nonisolated static func conversationTitle(from text: String) -> String {
        let normalized = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let maximumLength = 120
        guard normalized.count > maximumLength else { return normalized }
        let available = maximumLength - 1
        let leadingCount = (available + 1) / 2
        let trailingCount = available - leadingCount
        return String(normalized.prefix(leadingCount))
            + "…"
            + String(normalized.suffix(trailingCount))
    }
    private var isRestoringComposer = false
    var onDraftChanged: (@MainActor () -> Void)?
    var dialogDraft = AgentDialogDraft() {
        didSet { persistDecisionDraft() }
    }
    private var activeIntakeDraftKey: WorkflowIntakeDraftKey?
    private let toolExecutorFactory: (@MainActor (EditorViewModel) -> ToolExecutor)?

    var reviewParentIdleReason: String? {
        guard !isStreaming, !hostFollowUpStartInProgress else {
            return "Wait for the agent turn to finish before starting the review."
        }
        switch runtimeAdapter?.state {
        case .running, .cancelling:
            return "Wait for the agent runtime to finish before starting the review."
        default: return nil
        }
    }

    func requireReviewParentIdle() throws {
        if let reason = reviewParentIdleReason { throw ToolError(reason) }
    }

    func reviewChildBinding(leaseID: UUID) throws -> AgentReviewChildBinding {
        guard let currentSessionId, let editor, let home = editor.workingRoot,
              let root = DataRootResolver.dataRoot(of: home),
              let projectID = editor.projectId, let key = editor.openWorkingCopyKey,
              let generation = editor.openWorkingCopyGeneration,
              let workflow = try PipelineProductionPromptCompiler.workflow(editor: editor),
              editor.pipelinePhaseRunCoordinator.holdsMutation(projectRoot: root, id: leaseID) else {
            throw ToolError("The review has no current production project or owned phase job.")
        }
        return .init(originalChatID: currentSessionId, projectID: projectID,
            projectGenerationID: projectGenerationID, workingCopyKey: key, workingCopyGeneration: generation,
            projectRoot: home, dataRoot: root,
            trustedDeclaration: .init(packName: editor.declaredPluginName, binding: editor.declaredPluginBinding,
                productionContract: editor.declaredProductionContract), workflow: workflow, mutationLeaseID: leaseID)
    }

    func requireReviewChildBinding(_ expected: AgentReviewChildBinding) throws {
        let actual = try reviewChildBinding(leaseID: expected.mutationLeaseID)
        guard actual.projectID == expected.projectID, actual.projectGenerationID == expected.projectGenerationID,
              actual.workingCopyKey == expected.workingCopyKey, actual.workingCopyGeneration == expected.workingCopyGeneration,
              actual.projectRoot == expected.projectRoot, actual.dataRoot == expected.dataRoot,
              actual.trustedDeclaration == expected.trustedDeclaration, actual.workflow == expected.workflow,
              sessions.contains(where: { $0.id == expected.originalChatID }) else {
            throw ToolError("The review's production project changed. Start the review again.")
        }
    }

    func reviewChildHostContext(tools: [AgentRuntimeToolSchema]) async throws -> AgentRuntimeHostContext {
        guard let editor, let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }),
              let workflow = try PipelineProductionPromptCompiler.workflow(editor: editor) else {
            throw ToolError("Open the current production project before starting the review.")
        }
        let projectGeneration = projectGenerationID
        let generation = editor.openWorkingCopyGeneration
        let language = AgentInterfaceLanguage.current
        let preparation = Task.detached(priority: .userInitiated) {
            let contract = try PhaseContractRuntime.contract(workflow: workflow)
            let state = try ProjectStateBuilder.buildSnapshot(dataRoot: root, order: contract.order)
            guard state.nextPhase == "render_review" else { throw ToolError("Reach Render Review before starting the review.") }
            return try contract.renderReviewInstructions(revision: ProductionKnowledgePinStoreV1.revision(dataRoot: root))
        }
        let instructions = try await withTaskCancellationHandler {
            try await preparation.value
        } onCancel: { preparation.cancel() }
        try Task.checkCancellation()
        guard self.editor === editor, projectGenerationID == projectGeneration,
              editor.openWorkingCopyGeneration == generation,
              editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) == root,
              try PipelineProductionPromptCompiler.workflow(editor: editor) == workflow else {
            throw ToolError("The production project changed while preparing the review context.")
        }
        let pack = editor.declaredPluginBinding.map {
            AgentRuntimePackContext(id: $0.id, version: $0.version,
                projectSchema: $0.projectSchema, currentPhase: "render_review")
        }
        return .init(interfaceLanguage: language,
            baseInstructions: "You are reviewing one host-bound production context. Use only the two supplied review tools. Do not request detail tools or access project files.\n\n" + language.instruction,
            pack: pack, phaseInstructions: instructions, toolSchemas: tools, authority: [.toolSchemas, .toolExecution])
    }

    /// The API key a review bills to; nil where the backend uses no key.
    var reviewChildAccount: Int? { backend == .anthropicAPI ? apiKeyRevision : nil }

    func requireReviewChildAccount(_ approved: Int?) throws {
        guard reviewChildAccount == approved else {
            throw GateBlocked("The Anthropic API key changed. Prepare the review again to continue with the new key.")
        }
    }

    var reviewChildModelID: String? { backend == .anthropicAPI ? effectiveModel?.id : nil }
    var reviewChildRegistry: AgentReviewChildRegistry { ownedReviewChildRegistry }

    /// The approved review model, whatever the panel has selected since.
    private func reviewChildClient(modelID: String) -> AnthropicClient? {
        guard hasApiKey, let approved = AnthropicModelSelection.offered(
            id: modelID, models: availableModels, listIsCurrent: modelListIsCurrent) else { return nil }
        return AnthropicClient(apiKey: apiKey, model: approved)
    }

    @ObservationIgnored
    private lazy var ownedReviewChildRegistry = AgentReviewChildRegistry { [weak self] request in
        guard let self, self.backend == request.backend else { throw ToolError("The review backend changed.") }
        if let factory = self.reviewChildRuntimeFactory { return try factory(request) }
        return AgentReviewChildRuntime(apiClient: request.modelID.flatMap { self.reviewChildClient(modelID: $0) },
            cliPreflight: { [weak self] executable, directory in
                guard let preflight = self?.reviewChildCLIPreflight else {
                    throw ToolError("Claude Code review isolation could not verify the active managed policy. Ordinary chat remains available.")
                }
                try await preflight(executable, directory)
            })
    }
    @ObservationIgnored
    var reviewChildCLIPreflight: AgentReviewChildRuntime.CLIPreflight = { executable, directory in
        try await AgentReviewChildCLIIsolation.preflight(executable: executable, workingDirectory: directory)
    }
    @ObservationIgnored
    var reviewChildRuntimeFactory: AgentReviewChildRegistry.RuntimeFactory?

}

struct AgentMessage: Identifiable, Codable, Sendable, Equatable {
    enum Role: String, Codable { case user, assistant }
    let id: UUID
    let role: Role
    var blocks: [AgentContentBlock]
    var mentions: [AgentMention]
    var contextHint: String?
    /// A kickoff/starter turn the USER never typed — sent to the model to start the agent working,
    /// but NOT rendered in the transcript (showing it would be a fake, uneditable user message —
    /// a look into the kitchen). Default false; decodes as false for pre-existing sessions.
    var hidden: Bool = false
    /// Optional rendering for a structured user action whose blocks remain model-facing.
    var userPresentation: AgentUserPresentation?
    /// Host-authored tool-call metadata that never becomes provider-facing user content.
    var hostStateRecords: [AgentHostStateRecord]
    var isIncompleteAPIResponse: Bool = false
    /// Images sent with this turn; replayed on every later request so the history stays append-only.
    var attachedImages: [AgentRuntimeImage] = []
    /// Prefix digest of the API request that produced this assistant turn.
    var providerPrefixDigest: String?


    init(
        id: UUID = UUID(),
        role: Role,
        blocks: [AgentContentBlock],
        mentions: [AgentMention] = [],
        contextHint: String? = nil,
        hidden: Bool = false,
        userPresentation: AgentUserPresentation? = nil,
        hostStateRecords: [AgentHostStateRecord] = [],
        attachedImages: [AgentRuntimeImage] = []
    ) {
        self.id = id
        self.role = role
        self.blocks = blocks
        self.mentions = mentions
        self.contextHint = contextHint
        self.hidden = hidden
        self.userPresentation = userPresentation
        self.hostStateRecords = hostStateRecords
        self.attachedImages = attachedImages
    }

    private enum CodingKeys: String, CodingKey {
        case id, role, blocks, mentions, contextHint, hidden, userPresentation, hostStateRecords, isIncompleteAPIResponse
        case attachedImages, providerPrefixDigest
    }

    // Custom decode so `hidden` (added later) is optional: synthesized Codable would REQUIRE the key
    // and fail to decode pre-existing saved sessions, silently losing their chat history.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        role = try c.decode(Role.self, forKey: .role)
        blocks = try c.decode([AgentContentBlock].self, forKey: .blocks)
        mentions = try c.decodeIfPresent([AgentMention].self, forKey: .mentions) ?? []
        contextHint = try c.decodeIfPresent(String.self, forKey: .contextHint)
        hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        userPresentation = try c.decodeIfPresent(AgentUserPresentation.self, forKey: .userPresentation)
        hostStateRecords = try c.decodeIfPresent(
            [AgentHostStateRecord].self,
            forKey: .hostStateRecords
        ) ?? []
        isIncompleteAPIResponse = try c.decodeIfPresent(Bool.self, forKey: .isIncompleteAPIResponse) ?? false
        attachedImages = try c.decodeIfPresent([AgentRuntimeImage].self, forKey: .attachedImages) ?? []
        providerPrefixDigest = try c.decodeIfPresent(String.self, forKey: .providerPrefixDigest)

    }
}

enum AgentContentBlock: Codable, Sendable, Equatable {
    case text(String)
    case thinking(AnthropicThinkingBlock)
    case serverTool(AnthropicServerToolBlock)
    case toolUse(id: String, name: String, inputJSON: String)
    case toolResult(toolUseId: String, content: [ToolResult.Block], isError: Bool)

    private enum Kind: String, Codable { case text, thinking, serverTool, toolUse, toolResult }
    private enum CodingKeys: String, CodingKey {
        case kind, text, id, name, input, toolUseId, content, isError, thinking, serverTool
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Kind.self, forKey: .kind) {
        case .thinking:
            self = .thinking(try c.decode(AnthropicThinkingBlock.self, forKey: .thinking))
        case .serverTool:
            self = .serverTool(try c.decode(AnthropicServerToolBlock.self, forKey: .serverTool))
        case .text:
            self = .text(try c.decode(String.self, forKey: .text))
        case .toolUse:
            self = .toolUse(
                id: try c.decode(String.self, forKey: .id),
                name: try c.decode(String.self, forKey: .name),
                inputJSON: try c.decode(String.self, forKey: .input)
            )
        case .toolResult:
            self = .toolResult(
                toolUseId: try c.decode(String.self, forKey: .toolUseId),
                content: try c.decode([ToolResult.Block].self, forKey: .content),
                isError: try c.decode(Bool.self, forKey: .isError)
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .thinking(let block):
            try c.encode(Kind.thinking, forKey: .kind)
            try c.encode(block, forKey: .thinking)
        case .serverTool(let block):
            try c.encode(Kind.serverTool, forKey: .kind)
            try c.encode(block, forKey: .serverTool)
        case .text(let s):
            try c.encode(Kind.text, forKey: .kind)
            try c.encode(s, forKey: .text)
        case .toolUse(let id, let name, let inputJSON):
            try c.encode(Kind.toolUse, forKey: .kind)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
            try c.encode(inputJSON, forKey: .input)
        case .toolResult(let toolUseId, let content, let isError):
            try c.encode(Kind.toolResult, forKey: .kind)
            try c.encode(toolUseId, forKey: .toolUseId)
            try c.encode(content, forKey: .content)
            try c.encode(isError, forKey: .isError)
        }
    }
}
