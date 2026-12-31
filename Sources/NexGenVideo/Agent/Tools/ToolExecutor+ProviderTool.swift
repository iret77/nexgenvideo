import Foundation
import MCP

extension ToolExecutor {
    /// Runs one of `ProviderOperation.all` over the first activated provider whose live tool still has the
    /// checked input schema. The call waits for the user's spend approval.
    func runProviderTool(
        _ editor: EditorViewModel,
        _ args: [String: Any],
        origin: ToolCallOrigin
    ) async throws -> ToolResult {
        let tool = try args.requireString("tool")
        let providers = ProviderManifest.toolProvidersCheapestFirst()
        guard !providers.isEmpty else {
            throw ToolError("No provider MCP is configured. Add one in Settings \u{2192} Providers (MCP server URL) to use provider workflow tools.")
        }

        var offered: Set<String> = []

        for provider in providers {
            guard let client = await ProviderMCP.client(for: provider) else { continue }
            let tools: [MCPProviderClient.DiscoveredTool]
            do { tools = try await client.discoverTools() }
            catch { await client.disconnect(); continue }
            let runnable = ProviderOperation.runnable(tools, provider: provider)
            offered.formUnion(runnable.map(\.name))

            guard let match = runnable.first(where: { $0.name == tool }),
                  let inputSchema = tools.first(where: { $0.name == match.name })?.inputSchema else {
                await client.disconnect(); continue
            }
            let arguments: [String: Value]
            do { arguments = try match.arguments(args["arguments"]) }
            catch { await client.disconnect(); throw error }

            let authorization: GenerationAuthorization
            do {
                authorization = try GenerationBudgetGuard.authorizeUnknownPaidOperation(
                    modelId: match.name,
                    provider: provider,
                    transport: .mcp,
                    endpoint: match.name,
                    editor: editor
                )
            } catch {
                await client.disconnect()
                throw ToolError(error.localizedDescription)
            }

            // Paid, provider-side action → the user's final word (Cost-Guard), same as any render.
            // Cost is unknown for an arbitrary provider tool, so this always asks.
            let option = SpendOption(
                modelId: match.name,
                modelName: match.name,
                target: authorization.target,
                requiresCatalogAvailability: false
            )
            let approval = SpendApproval(
                id: UUID().uuidString,
                recommendedOptionId: option.id,
                options: [option],
                actionLabel: "Run \(match.name)"
            )
            await client.disconnect()
            let release: @MainActor (EditorViewModel) -> Void = { editor in
                try? editor.recordSpendEvent(
                    authorization: authorization,
                    kind: .released,
                    note: "The provider tool was not submitted."
                )
            }
            do {
                return try editor.agentService.requestSpendApproval(
                    approval,
                    origin: origin,
                    editor: editor,
                    pipelineScope: try spendPipelineScope(
                        tool: .runProviderTool,
                        editor: editor
                    ),
                    cancel: release,
                    execute: { editor, _ in
                        guard let approvedClient = await ProviderMCP.client(for: provider) else {
                            throw ToolError("\(provider.displayName) is no longer connected.")
                        }
                        let currentTools: [MCPProviderClient.DiscoveredTool]
                        do {
                            currentTools = try await approvedClient.discoverTools()
                        } catch {
                            await approvedClient.disconnect()
                            throw ToolError(
                                "Couldn't revalidate \(provider.displayName): \(error.localizedDescription)"
                            )
                        }
                        guard currentTools.contains(where: { $0.name == match.name && $0.inputSchema == inputSchema }) else {
                            await approvedClient.disconnect()
                            throw ToolError(
                                "\(provider.displayName) no longer offers \(match.name) with the approved inputs. Nothing was sent."
                            )
                        }
                        ActiveSpendTransactions.begin(authorization.transactionId)
                        defer { ActiveSpendTransactions.end(authorization.transactionId) }
                        do {
                            try authorization.projectMutationScope?.requireCurrent(editor: editor)
                        } catch {
                            await approvedClient.disconnect()
                            throw error
                        }
                        let ledgerRequestID = UUID().uuidString
                        var approved = authorization
                        approved.approvedAt = GenerationController.approvedAt
                        approved.startedAutomatically = GenerationController.startedAutomatically
                        do {
                            let texts = try await PaidSend.$approval.withValue({ [approved] in
                                try editor.generationService.requireApprovalSinceRefusal(genInput: nil, authorization: approved, editor: editor)
                            }) {
                                try await approvedClient.callTool(name: match.name, arguments: arguments, inputSchema: inputSchema)
                            }
                            await approvedClient.disconnect()
                            let outcome = Self.providerToolOutcome(payloads: texts, tools: currentTools)
                            // The receipt carries the provider's own job id when it returned one, so it stays queryable.
                            try? editor.recordSpendEvent(
                                authorization: authorization,
                                kind: .submitted,
                                providerRequestId: outcome.jobID ?? ledgerRequestID,
                                providerRequestResumable: outcome.queryable,
                                money: authorization.estimate
                            )
                            guard outcome.ended else {
                                return .ok(
                                    "\(match.name) on \(provider.displayName) accepted the request"
                                        + (outcome.jobID.map { " as job \($0)" } ?? "")
                                        + " and has not finished. Nothing was imported; its spend stays open until the provider confirms the end."
                                )
                            }
                            try? editor.recordSpendEvent(
                                authorization: authorization,
                                kind: .settled,
                                note: "The provider tool reported no cost for this run."
                            )
                            let body = texts.joined(separator: "\n")
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            if body.isEmpty {
                                return .ok(
                                    "\(match.name) ran on \(provider.displayName) with no text output."
                                )
                            }
                            return .ok(
                                "\(match.name) (\(provider.displayName)):\n\(body)\n\nIf this returned media URLs, import them with import_media before using them on the timeline."
                            )
                        } catch let error as MCPProviderClient.ClientError where error.isToolChanged {
                            await approvedClient.disconnect()
                            release(editor)
                            throw ToolError(error.localizedDescription)
                        } catch let error as PaidSend.Withheld {
                            await approvedClient.disconnect()
                            release(editor)
                            throw ToolError(error.localizedDescription)
                        } catch {
                            await approvedClient.disconnect()
                            // The call may have reached the provider, so it is booked as submitted, never released.
                            try? editor.recordSpendEvent(
                                authorization: authorization,
                                kind: .submitted,
                                providerRequestId: ledgerRequestID,
                                money: authorization.estimate
                            )
                            if GenerationService.providerRunEnded(after: error) {
                                try? editor.recordSpendEvent(
                                    authorization: authorization,
                                    kind: .settled,
                                    note: "The provider tool ended without a result: \(error.localizedDescription)"
                                )
                            }
                            return .error(
                                "\(match.name) on \(provider.displayName) failed after submission: \(error.localizedDescription)"
                            )
                        }
                    }
                )
            } catch {
                release(editor)
                throw error
            }
        }

        throw ToolError("run_provider_tool can't run '\(tool)'. "
            + (offered.isEmpty ? "No connected provider offers an operation it can run."
                : "It can run: \(offered.sorted().joined(separator: ", ")).")
            + " For new media use compile_prompt with a generate tool, for upscaling upscale_media.")
    }

    struct ProviderToolOutcome: Equatable, Sendable {
        let jobID: String?
        let queryable: Bool
        let ended: Bool
    }

    /// Ends the run only on a stated terminal status, or on a plain answer with neither job id nor status.
    nonisolated static func providerToolOutcome(
        payloads: [String],
        tools: [MCPProviderClient.DiscoveredTool]
    ) -> ProviderToolOutcome {
        let jobID = MCPGenerationLifecycle.submission(from: payloads).jobID.flatMap { $0.isEmpty ? nil : $0 }
        let queryable = jobID != nil && MCPGenerationLifecycle.statusTool(in: tools) != nil
        guard MCPGenerationLifecycle.explicitStatus(from: payloads) != nil else {
            // A missing status is a plain answer; a null or non-string status is an unconfirmed one.
            let plainAnswer = jobID == nil && !MCPGenerationLifecycle.declaresStatus(in: payloads)
            return ProviderToolOutcome(jobID: jobID, queryable: queryable, ended: plainAnswer)
        }
        switch MCPGenerationLifecycle.status(from: payloads) {
        case .succeeded, .failed:
            return ProviderToolOutcome(jobID: jobID, queryable: queryable, ended: true)
        case .pending, .unknown:
            return ProviderToolOutcome(jobID: jobID, queryable: queryable, ended: false)
        }
    }
}
