import Foundation
import MCP

protocol MCPToolCalling: Sendable {
    func callTool(name: String, arguments: [String: Value]) async throws -> [String]
    func callGenerationTool(
        name: String,
        arguments: [String: Value],
        onDispatched: @escaping @MainActor @Sendable () -> Void
    ) async throws -> [String]
}

extension MCPToolCalling {
    func callGenerationTool(
        name: String,
        arguments: [String: Value],
        onDispatched: @escaping @MainActor @Sendable () -> Void
    ) async throws -> [String] {
        try await PaidSend.requireApproval()
        let payloads = try await callTool(name: name, arguments: arguments)
        await onDispatched()
        return payloads
    }
}

extension MCPProviderClient: MCPToolCalling {}

enum MCPGenerationExecutor {
    private struct TerminalProviderState: LocalizedError {
        let message: String
        var resultUnread = false
        var contentRefusal: ProviderContentRefusal? = nil
        var errorDescription: String? { message }
    }

    struct JobFailure: LocalizedError, ProviderRunEndReporting {
        let jobID: String
        let message: String
        /// True only when the provider itself reported a terminal state for every job of the request.
        var providerRunEnded = false
        var resultUnread = false
        /// Every job the request started, when the provider accepted more than one.
        var requestJobIDs: [String] = []
        var contentRefusal: ProviderContentRefusal? = nil

        var jobIDs: [String] { requestJobIDs.isEmpty ? [jobID] : requestJobIDs }
        var errorDescription: String? { "Provider job '\(jobID)' failed: \(message)" }
    }

    struct Result: Equatable {
        /// Every job the request started, in the order the provider listed them.
        let jobIDs: [String]
        let output: MCPGenerationLifecycle.Output

        var jobID: String? { jobIDs.first }
        var outputURLs: [String] { output.urls }
    }

    static func run(
        generationTool: MCPProviderClient.DiscoveredTool,
        arguments: [String: Value],
        tools: [MCPProviderClient.DiscoveredTool],
        provider: GenerationProvider,
        client: any MCPToolCalling,
        maxPollAttempts: Int = 600,
        pollIntervalNanoseconds: UInt64 = 3_000_000_000,
        timeoutSeconds: TimeInterval = 30 * 60,
        onSubmissionDispatched: (@MainActor @Sendable () -> Void)? = nil,
        onJobAccepted: (@Sendable ([String]) async -> Void)? = nil
    ) async throws -> Result {
        let hasLifecycle = hasUsableLifecycle(tools: tools)
        let hasDirectOutput = hasDirectOutputContract(generationTool)
        let hasSynchronousOutput = MCPGenerationArguments.supportsSynchronousCompletion(
            schema: generationTool.inputSchema
        ) && MCPGenerationArguments.requestsSynchronousCompletion(arguments: arguments)
        guard hasLifecycle || hasDirectOutput || hasSynchronousOutput else {
            throw GenerationBackendError.transport(
                "\(provider.displayName)'s generation tool exposes no proven direct, synchronous, or asynchronous media result path. No job was submitted."
            )
        }
        // Without a listener nothing waits for the main actor between the submission and its first poll.
        let payloads: [String]
        if let onSubmissionDispatched {
            payloads = try await answer {
                try await client.callGenerationTool(
                    name: generationTool.name,
                    arguments: arguments,
                    onDispatched: onSubmissionDispatched
                )
            }
        } else {
            try await PaidSend.requireApproval()
            payloads = try await answer { try await client.callTool(name: generationTool.name, arguments: arguments) }
        }
        let allowRootURL = MCPGenerationLifecycle.outputSchemaAllowsRootURL(
            generationTool.outputSchema
        )
        let submission = MCPGenerationLifecycle.submission(
            from: payloads,
            allowRootURL: allowRootURL
        )
        // Every job id must be on record before any polling an interruption could cut short.
        if !submission.jobIDs.isEmpty, let onJobAccepted { await onJobAccepted(submission.jobIDs) }
        let inferred = MCPGenerationLifecycle.status(from: payloads, allowRootURL: allowRootURL)
        // A job id with any status tool needs a stated terminal status; a media schema proves no completion.
        let isAsyncAcceptance = submission.jobID != nil && MCPGenerationLifecycle.statusTool(in: tools) != nil
        let acceptance: MCPGenerationLifecycle.Status
        if MCPGenerationLifecycle.explicitStatus(from: payloads) != nil {
            acceptance = inferred
        } else if isAsyncAcceptance {
            acceptance = .pending
        } else if MCPGenerationLifecycle.declaresStatus(in: payloads) {
            // Only a response without any status field may infer success from its media.
            acceptance = .unknown(nil)
        } else {
            acceptance = inferred
        }
        if submission.jobIDs.count > 1 {
            // Without a usable job lifecycle, media the provider answered with directly is all there is to collect.
            if !hasLifecycle, case .succeeded = acceptance, !submission.output.isEmpty {
                return Result(jobIDs: submission.jobIDs, output: submission.output)
            }
            return try await collectJobs(
                submission.jobIDs,
                hasLifecycle: hasLifecycle,
                provider: provider,
                tools: tools,
                client: client,
                maxPollAttempts: maxPollAttempts,
                pollIntervalNanoseconds: pollIntervalNanoseconds,
                timeoutSeconds: timeoutSeconds
            )
        }
        switch acceptance {
        case .succeeded where !submission.output.isEmpty:
            return Result(jobIDs: submission.jobIDs, output: submission.output)
        case .succeeded:
            if let jobID = submission.jobID {
                do {
                    if let output = try await fetchResult(jobID: jobID, provider: provider, tools: tools, client: client) {
                        return Result(jobIDs: [jobID], output: output)
                    }
                } catch {
                    throw JobFailure(jobID: jobID, message: error.message, providerRunEnded: true,
                        resultUnread: error.resultUnread, contentRefusal: error.contentRefusal)
                }
                guard hasLifecycle else {
                    throw JobFailure(jobID: jobID, message: "\(provider.displayName) is still preparing the result.",
                        providerRunEnded: true, resultUnread: true)
                }
                break
            }
            throw ProviderRunEndedError(
                message: "\(provider.displayName)'s MCP reported success without output media or a job identifier."
            )
        case .failed(let message):
            let refusal = MCPGenerationLifecycle.contentRefusal(from: payloads, provider: provider, endpoint: generationTool.name)
            if let jobID = submission.jobID {
                throw JobFailure(jobID: jobID, message: message, providerRunEnded: true, contentRefusal: refusal)
            }
            throw ProviderRunEndedError(message: message, contentRefusal: refusal)
        case .pending:
            break
        case .unknown:
            if submission.jobID == nil, !submission.output.isEmpty {
                throw GenerationBackendError.transport(
                    "\(provider.displayName)'s MCP returned media without a valid job status, so its result is not confirmed."
                )
            }
        }
        guard let jobID = submission.jobID else {
            throw GenerationBackendError.transport(
                "\(provider.displayName)'s MCP returned neither a job identifier nor output media."
            )
        }
        guard hasLifecycle else {
            let cancellation = await cancelAcceptedJobIndependently(
                jobID: jobID,
                tools: tools,
                client: client
            )
            throw JobFailure(
                jobID: jobID,
                message: "\(provider.displayName)'s MCP accepted the job but exposes no usable asynchronous media result path. \(cancellation)"
            )
        }
        do {
            let output = try await poll(
                jobID: jobID,
                provider: provider,
                tools: tools,
                client: client,
                maxAttempts: maxPollAttempts,
                intervalNanoseconds: pollIntervalNanoseconds,
                deadline: Date().addingTimeInterval(timeoutSeconds),
                timeoutSeconds: timeoutSeconds
            )
            return Result(jobIDs: [jobID], output: output)
        } catch let terminal as TerminalProviderState {
            throw JobFailure(jobID: jobID, message: terminal.message, providerRunEnded: true,
                resultUnread: terminal.resultUnread, contentRefusal: terminal.contentRefusal)
        } catch {
            let cancellation = await cancelAcceptedJobIndependently(
                jobID: jobID,
                tools: tools,
                client: client
            )
            let reason = error is CancellationError || Task.isCancelled
                ? "Generation cancelled."
                : error.localizedDescription
            throw JobFailure(
                jobID: jobID,
                message: "\(reason) \(cancellation)"
            )
        }
    }

    /// Polls every job one request started, under one deadline, and returns their media in order.
    /// A job that fails or cannot be followed fails the request, and every job still running is cancelled.
    private static func collectJobs(
        _ jobIDs: [String],
        hasLifecycle: Bool,
        provider: GenerationProvider,
        tools: [MCPProviderClient.DiscoveredTool],
        client: any MCPToolCalling,
        maxPollAttempts: Int,
        pollIntervalNanoseconds: UInt64,
        timeoutSeconds: TimeInterval
    ) async throws -> Result {
        let listing = "This request started \(jobIDs.count) provider jobs: \(jobIDs.joined(separator: ", "))."
        guard hasLifecycle else {
            let cancellation = await cancelAcceptedJobsIndependently(jobIDs, tools: tools, client: client)
            throw JobFailure(
                jobID: jobIDs[0],
                message: "\(provider.displayName)'s MCP accepted the request but exposes no usable asynchronous media result path to collect each job. \(listing) \(cancellation)",
                requestJobIDs: jobIDs
            )
        }
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var media: [MCPGenerationLifecycle.OutputMedia] = []
        for (index, jobID) in jobIDs.enumerated() {
            do {
                let output = try await poll(
                    jobID: jobID,
                    provider: provider,
                    tools: tools,
                    client: client,
                    maxAttempts: maxPollAttempts,
                    intervalNanoseconds: pollIntervalNanoseconds,
                    deadline: deadline,
                    timeoutSeconds: timeoutSeconds
                )
                media.append(contentsOf: output.media)
            } catch let terminal as TerminalProviderState {
                let unfinished = Array(jobIDs[(index + 1)...])
                var message = "\(terminal.message) \(listing)"
                if !unfinished.isEmpty {
                    let cancellation = await cancelAcceptedJobsIndependently(unfinished, tools: tools, client: client)
                    message += " \(cancellation)"
                }
                throw JobFailure(
                    jobID: jobID,
                    message: message,
                    providerRunEnded: unfinished.isEmpty,
                    resultUnread: terminal.resultUnread,
                    requestJobIDs: jobIDs,
                    contentRefusal: terminal.contentRefusal
                )
            } catch {
                let reason = error is CancellationError || Task.isCancelled
                    ? "Generation cancelled."
                    : error.localizedDescription
                let cancellation = await cancelAcceptedJobsIndependently(
                    Array(jobIDs[index...]),
                    tools: tools,
                    client: client
                )
                throw JobFailure(
                    jobID: jobID,
                    message: "\(reason) \(listing) \(cancellation)",
                    requestJobIDs: jobIDs
                )
            }
        }
        return Result(jobIDs: jobIDs, output: MCPGenerationLifecycle.Output(media: media))
    }

    static func hasProvenResultPath(
        generationTool: MCPProviderClient.DiscoveredTool,
        tools: [MCPProviderClient.DiscoveredTool]
    ) -> Bool {
        hasDirectOutputContract(generationTool)
            || MCPGenerationArguments.supportsSynchronousCompletion(
                schema: generationTool.inputSchema
            )
            || hasUsableLifecycle(tools: tools)
    }

    static func hasUsableLifecycle(
        tools: [MCPProviderClient.DiscoveredTool]
    ) -> Bool {
        lifecycleGap(tools: tools) == nil
    }

    /// A tool error that states a refusal is the provider's answer about the job, not a failed call.
    private static func answer(_ call: () async throws -> [String]) async throws -> [String] {
        do { return try await call() } catch MCPProviderClient.ClientError.refused(_, let payloads) { return payloads }
    }

    /// What keeps an accepted job from yielding its media, or nil when the lifecycle is usable.
    static func lifecycleGap(
        tools: [MCPProviderClient.DiscoveredTool]
    ) -> String? {
        guard let statusTool = MCPGenerationLifecycle.statusTool(in: tools) else {
            return "no job-status tool"
        }
        guard (try? MCPGenerationArguments.makeJob(
            jobID: "preflight-job",
            schema: statusTool.inputSchema,
            sync: false
        )) != nil else {
            return "its job-status tool \(statusTool.name) takes arguments NexGenVideo cannot fill"
        }
        guard MCPGenerationLifecycle.outputSchemaSupportsMedia(statusTool.outputSchema)
                || usableResultTool(in: tools) != nil else {
            return "no tool returns the finished media"
        }
        return nil
    }

    static func hasDirectOutputContract(
        _ tool: MCPProviderClient.DiscoveredTool
    ) -> Bool {
        MCPGenerationLifecycle.outputSchemaSupportsMedia(tool.outputSchema)
    }

    private static func usableResultTool(
        in tools: [MCPProviderClient.DiscoveredTool]
    ) -> MCPProviderClient.DiscoveredTool? {
        guard let tool = MCPGenerationLifecycle.resultTool(in: tools),
              tool.outputSchema == nil
                || MCPGenerationLifecycle.outputSchemaSupportsMedia(tool.outputSchema),
              (try? MCPGenerationArguments.makeJob(
                jobID: "preflight-job",
                schema: tool.inputSchema
              )) != nil else {
            return nil
        }
        return tool
    }

    private static func cancelAcceptedJob(
        jobID: String,
        tools: [MCPProviderClient.DiscoveredTool],
        client: any MCPToolCalling
    ) async -> String {
        guard let cancelTool = MCPGenerationLifecycle.cancelTool(in: tools) else {
            return "No compatible cancellation tool is available; the provider may still charge for the accepted job."
        }
        do {
            let arguments = try MCPGenerationArguments.makeJob(
                jobID: jobID,
                schema: cancelTool.inputSchema
            )
            _ = try await client.callTool(name: cancelTool.name, arguments: arguments)
            return "NexGenVideo sent a cancellation request for the accepted job."
        } catch {
            return "Cancellation failed (\(error.localizedDescription)); the provider may still charge for the accepted job."
        }
    }

    private static func cancelAcceptedJobIndependently(
        jobID: String,
        tools: [MCPProviderClient.DiscoveredTool],
        client: any MCPToolCalling
    ) async -> String {
        guard GenerationBatchExecutionLifetime.current?.isAbandoned != true else {
            return "Local restoration stopped; the provider job remains available for later reconciliation."
        }
        let cancellation = Task.detached {
            await cancelAcceptedJob(jobID: jobID, tools: tools, client: client)
        }
        return await cancellation.value
    }

    private static func cancelAcceptedJobsIndependently(
        _ jobIDs: [String],
        tools: [MCPProviderClient.DiscoveredTool],
        client: any MCPToolCalling
    ) async -> String {
        var notes: [String] = []
        for jobID in jobIDs {
            let note = await cancelAcceptedJobIndependently(jobID: jobID, tools: tools, client: client)
            notes.append("Job '\(jobID)': \(note)")
        }
        return notes.joined(separator: " ")
    }

    /// One status call for an accepted job; nil when the provider exposes no status tool.
    static func status(
        jobID: String,
        provider: GenerationProvider,
        tools: [MCPProviderClient.DiscoveredTool],
        client: any MCPToolCalling
    ) async throws -> ProviderRunStatus? {
        guard let statusTool = MCPGenerationLifecycle.statusTool(in: tools) else { return nil }
        let payloads = try await statusPayloads(jobID: jobID, statusTool: statusTool, client: client)
        switch jobStatus(from: payloads, statusTool: statusTool) {
        case .pending:
            return .running
        case .succeeded(let output) where !output.isEmpty:
            return .completed(nil)
        case .succeeded:
            return try await resultStatus(jobID: jobID, provider: provider, tools: tools, client: client)
        case .failed(let message):
            if let refusal = MCPGenerationLifecycle.contentRefusal(from: payloads, provider: provider) {
                return .refused(refusal, message, nil)
            }
            return .failed(message, nil)
        case .unknown(let value):
            throw GenerationBackendError.transport("The provider MCP returned an unsupported job status: \(value ?? "<missing>").")
        }
    }

    /// A finished job without media may still be refused, and only its result says so.
    private static func resultStatus(
        jobID: String,
        provider: GenerationProvider,
        tools: [MCPProviderClient.DiscoveredTool],
        client: any MCPToolCalling
    ) async throws -> ProviderRunStatus {
        guard let resultTool = usableResultTool(in: tools) else { return .completed(nil) }
        let arguments = try MCPGenerationArguments.makeJob(jobID: jobID, schema: resultTool.inputSchema)
        let payloads = try await answer { try await client.callTool(name: resultTool.name, arguments: arguments) }
        switch MCPGenerationLifecycle.status(from: payloads) {
        case .pending where MCPGenerationLifecycle.resultOutput(from: payloads).isEmpty:
            return .running
        case .failed(let message):
            if let refusal = MCPGenerationLifecycle.contentRefusal(from: payloads, provider: provider) {
                return .refused(refusal, message, nil)
            }
            return .failed(message, nil)
        default:
            return .completed(nil)
        }
    }

    /// One status read for an interrupted accepted job, with its media; never submits anything new.
    static func resumedOutput(
        jobID: String,
        provider: GenerationProvider,
        tools: [MCPProviderClient.DiscoveredTool],
        client: any MCPToolCalling
    ) async throws -> MCPGenerationLifecycle.Output {
        guard let statusTool = MCPGenerationLifecycle.statusTool(in: tools) else {
            throw GenerationBackendError.transport("\(provider.displayName)'s MCP exposes no job-status tool.")
        }
        let payloads = try await statusPayloads(jobID: jobID, statusTool: statusTool, client: client)
        switch jobStatus(from: payloads, statusTool: statusTool) {
        case .succeeded(let output) where !output.isEmpty:
            return output
        case .succeeded:
            let output: MCPGenerationLifecycle.Output?
            do { output = try await fetchResult(jobID: jobID, provider: provider, tools: tools, client: client) }
            catch {
                throw ProviderRunEndedError(message: error.message, resultUnread: error.resultUnread,
                    contentRefusal: error.contentRefusal)
            }
            guard let output else {
                throw GenerationRequestError.gate("\(provider.displayName) is still preparing the result. Resume this batch later.")
            }
            return output
        case .failed(let message):
            throw ProviderRunEndedError(message: message,
                contentRefusal: MCPGenerationLifecycle.contentRefusal(from: payloads, provider: provider))
        case .pending:
            throw GenerationRequestError.gate("The \(provider.displayName) job is still running. Resume this batch later.")
        case .unknown(let value):
            throw GenerationBackendError.transport(
                "\(provider.displayName)'s MCP returned an unsupported job status: \(value ?? "<missing>")."
            )
        }
    }

    /// A failed status query says nothing about the job itself, so it can never end the run.
    private static func statusPayloads(
        jobID: String,
        statusTool: MCPProviderClient.DiscoveredTool,
        client: any MCPToolCalling
    ) async throws -> [String] {
        do {
            let arguments = try MCPGenerationArguments.makeJob(jobID: jobID, schema: statusTool.inputSchema, sync: false)
            return try await answer { try await client.callTool(name: statusTool.name, arguments: arguments) }
        } catch {
            throw JobFailure(jobID: jobID, message: error.localizedDescription, providerRunEnded: false)
        }
    }

    /// An accepted job's status poll: success inferred from media alone, or a null status, is unknown.
    static func jobStatus(
        from payloads: [String],
        statusTool: MCPProviderClient.DiscoveredTool
    ) -> MCPGenerationLifecycle.Status {
        guard MCPGenerationLifecycle.explicitStatus(from: payloads) != nil else { return .unknown(nil) }
        return MCPGenerationLifecycle.status(
            from: payloads,
            allowRootURL: MCPGenerationLifecycle.outputSchemaAllowsRootURL(statusTool.outputSchema)
        )
    }

    private static func poll(
        jobID: String,
        provider: GenerationProvider,
        tools: [MCPProviderClient.DiscoveredTool],
        client: any MCPToolCalling,
        maxAttempts: Int,
        intervalNanoseconds: UInt64,
        deadline: Date,
        timeoutSeconds: TimeInterval
    ) async throws -> MCPGenerationLifecycle.Output {
        guard let statusTool = MCPGenerationLifecycle.statusTool(in: tools) else {
            throw GenerationBackendError.transport(
                "\(provider.displayName)'s MCP accepted job '\(jobID)' but exposes no job-status tool."
            )
        }
        var unknownStatuses = 0
        for attempt in 0..<max(1, maxAttempts) {
            try Task.checkCancellation()
            guard Date() < deadline else { break }
            let arguments = try MCPGenerationArguments.makeJob(
                jobID: jobID,
                schema: statusTool.inputSchema,
                sync: false
            )
            let payloads = try await answer { try await client.callTool(name: statusTool.name, arguments: arguments) }
            switch jobStatus(from: payloads, statusTool: statusTool) {
            case .pending:
                unknownStatuses = 0
                ProviderStatusSignal.confirmRunning()
                if attempt + 1 < maxAttempts, intervalNanoseconds > 0 {
                    try await Task.sleep(nanoseconds: intervalNanoseconds)
                }
            case .unknown(let value):
                unknownStatuses += 1
                guard unknownStatuses < 3 else {
                    throw GenerationBackendError.transport(
                        "\(provider.displayName)'s MCP returned an unsupported job status: \(value ?? "<missing>")."
                    )
                }
                if attempt + 1 < maxAttempts, intervalNanoseconds > 0 {
                    try await Task.sleep(nanoseconds: intervalNanoseconds)
                }
            case .failed(let message):
                throw TerminalProviderState(message: message,
                    contentRefusal: MCPGenerationLifecycle.contentRefusal(from: payloads, provider: provider))
            case .succeeded(let output) where !output.isEmpty:
                return output
            case .succeeded:
                if let output = try await fetchResult(jobID: jobID, provider: provider, tools: tools, client: client) {
                    return output
                }
                unknownStatuses = 0
                ProviderStatusSignal.confirmRunning()
                if attempt + 1 < maxAttempts, intervalNanoseconds > 0 {
                    try await Task.sleep(nanoseconds: intervalNanoseconds)
                }
            }
        }
        let minutes = max(1, Int(timeoutSeconds / 60))
        throw GenerationBackendError.transport(
            "\(provider.displayName)'s MCP job '\(jobID)' did not finish within \(minutes) minutes."
        )
    }

    /// Nil while the provider still prepares the media. Only a failure it reports itself is final; anything else can be read again.
    private static func fetchResult(
        jobID: String,
        provider: GenerationProvider,
        tools: [MCPProviderClient.DiscoveredTool],
        client: any MCPToolCalling
    ) async throws(TerminalProviderState) -> MCPGenerationLifecycle.Output? {
        let missing = TerminalProviderState(
            message: "\(provider.displayName)'s MCP completed job '\(jobID)' without output media.",
            resultUnread: true
        )
        guard let resultTool = usableResultTool(in: tools) else { throw missing }
        let payloads: [String]
        do {
            let arguments = try MCPGenerationArguments.makeJob(jobID: jobID, schema: resultTool.inputSchema)
            payloads = try await answer { try await client.callTool(name: resultTool.name, arguments: arguments) }
        } catch {
            throw TerminalProviderState(message: error.localizedDescription, resultUnread: true)
        }
        let status = MCPGenerationLifecycle.status(from: payloads)
        if case .failed(let message) = status {
            throw TerminalProviderState(message: message,
                contentRefusal: MCPGenerationLifecycle.contentRefusal(from: payloads, provider: provider))
        }
        let output = MCPGenerationLifecycle.resultOutput(from: payloads)
        if output.isEmpty {
            if case .pending = status { return nil }
            throw missing
        }
        return output
    }
}
