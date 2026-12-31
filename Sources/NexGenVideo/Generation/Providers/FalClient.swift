import Foundation

/// Minimal async client for the fal.ai queue API.
/// https://docs.fal.ai/model-endpoints/queue
///
/// Boundary types are kept `Sendable` (`Data` in / `Data` out) so callers on
/// other isolation domains can use it under Swift 6 strict concurrency; the
/// non-`Sendable` JSON dictionaries live only inside the actor.
actor FalClient {
    let apiKey: String
    private let session: URLSession
    private let pollIntervalNanoseconds: UInt64
    private let retryBaseDelayNanoseconds: UInt64
    private let maxWaitSeconds: TimeInterval
    private let maxInvalidStatusResponses: Int
    private let discoveryRequestSeconds: TimeInterval
    private let discoveryPacing: FalDiscoveryPacing
    private var lifecycleByRequestID: [String: LifecycleURLs] = [:]

    init(
        apiKey: String,
        session: URLSession = .shared,
        pollIntervalNanoseconds: UInt64 = 1_500_000_000,
        retryBaseDelayNanoseconds: UInt64 = 1_000_000_000,
        maxWaitSeconds: TimeInterval = 30 * 60,
        maxInvalidStatusResponses: Int = 5,
        discoveryRequestSeconds: TimeInterval = 30,
        discoveryPacing: FalDiscoveryPacing = FalDiscoveryPacing()
    ) {
        self.apiKey = apiKey
        self.session = session
        self.pollIntervalNanoseconds = pollIntervalNanoseconds
        self.retryBaseDelayNanoseconds = retryBaseDelayNanoseconds
        self.maxWaitSeconds = maxWaitSeconds.isFinite
            ? min(max(0, maxWaitSeconds), 24 * 60 * 60)
            : 24 * 60 * 60
        self.maxInvalidStatusResponses = max(1, maxInvalidStatusResponses)
        self.discoveryRequestSeconds = discoveryRequestSeconds.isFinite ? min(max(0, discoveryRequestSeconds), 30) : 30
        self.discoveryPacing = discoveryPacing
    }

    private static let queueBase = "https://queue.fal.run"
    private static let statusRetryPolicy = RetryPolicy(
        maxRetries: 5,
        statusCodes: [429, 500, 502, 503, 504]
    )
    private static let resultRetryPolicy = RetryPolicy(
        maxRetries: 3,
        statusCodes: [429, 500, 502, 503, 504]
    )
    private static let catalogPageLimit = 100
    private static let maxCatalogPagesPerCategory = 10
    /// Rate limits are paced per pass in `discoveryGET`, not retried per request.
    private static let discoveryRetryPolicy = RetryPolicy(
        maxRetries: 3,
        statusCodes: [500, 502, 503, 504],
        returnsOnRetryAfterPastDeadline: true
    )

    func availableImageModelIds() async throws -> Set<String> {
        var ids = Set<String>()
        for category in ["text-to-image", "image-to-image"] {
            var cursor: String?
            var seenCursors = Set<String>()
            for pageNumber in 1...Self.maxCatalogPagesPerCategory {
                var components = URLComponents(string: "https://api.fal.ai/v1/models")!
                var query = [
                    URLQueryItem(name: "category", value: category),
                    URLQueryItem(name: "status", value: "active"),
                    URLQueryItem(name: "limit", value: String(Self.catalogPageLimit)),
                ]
                if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
                components.queryItems = query
                guard let url = components.url else {
                    throw GenerationBackendError.transport("Invalid fal.ai model-catalog URL")
                }
                let request = makeRequest(url: url, method: "GET", body: nil)
                let response = try await send(
                    request,
                    retryPolicy: Self.statusRetryPolicy,
                    deadline: Date().addingTimeInterval(30)
                )
                try Self.throwIfError(
                    response,
                    request: request,
                    operation: "model catalog",
                    json: Self.parse(response.data)
                )
                let page = try JSONDecoder().decode(ModelCatalogPage.self, from: response.data)
                guard page.models.count <= Self.catalogPageLimit else {
                    throw GenerationBackendError.transport(
                        "fal.ai model catalog exceeded the requested page size for \(category)"
                    )
                }
                let pageIDs = try page.models.map { model in
                    guard Self.isUsableCatalogEndpointID(model.endpointId) else {
                        throw GenerationBackendError.transport(
                            "fal.ai model catalog returned an invalid endpoint_id for \(category)"
                        )
                    }
                    return model.endpointId
                }
                ids.formUnion(pageIDs)

                let nextCursor = page.nextCursor.flatMap { value in
                    value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
                }
                let continuationCursor: String?
                switch (page.hasMore, nextCursor) {
                case (true, .some(let nextCursor)):
                    continuationCursor = nextCursor
                case (true, .none):
                    throw GenerationBackendError.transport(
                        "fal.ai model catalog reported another page without a cursor for \(category)"
                    )
                case (false, .some):
                    throw GenerationBackendError.transport(
                        "fal.ai model catalog returned conflicting terminal pagination for \(category)"
                    )
                case (false, .none):
                    continuationCursor = nil
                case (nil, .some(let nextCursor)):
                    continuationCursor = nextCursor
                case (nil, .none) where page.models.count < Self.catalogPageLimit:
                    continuationCursor = nil
                case (nil, .none):
                    throw GenerationBackendError.transport(
                        "fal.ai model catalog returned an ambiguous full page for \(category)"
                    )
                }
                if page.models.isEmpty, continuationCursor != nil {
                    throw GenerationBackendError.transport(
                        "fal.ai model catalog returned an empty page with a continuation cursor for \(category)"
                    )
                }
                guard let nextCursor = continuationCursor else { break }
                guard pageNumber < Self.maxCatalogPagesPerCategory else {
                    throw GenerationBackendError.transport(
                        "fal.ai model catalog exceeded the safe page limit for \(category)"
                    )
                }
                guard seenCursors.insert(nextCursor).inserted else {
                    throw GenerationBackendError.transport(
                        "fal.ai model catalog repeated a cursor for \(category)"
                    )
                }
                cursor = nextCursor
            }
        }
        return ids
    }

    /// Submit a job to the queue; `inputBody` is the serialized input object with its fields at
    /// the top level (the HTTP queue API's shape — not the SDK's `{"input": …}`). Returns the request id.
    func submit(endpoint: String, inputBody: Data) async throws -> String {
        let route = try Self.route(endpoint: endpoint)
        let request = makeRequest(url: route.submitURL, method: "POST", body: inputBody)
        try await PaidSend.requireApproval()
        let response: Response
        do {
            response = try await send(request)
        } catch {
            throw SubmissionOutcomeUnknownError(
                ledgerRequestID: "unknown-\(UUID().uuidString)",
                message: "fal.ai did not return a submission receipt. The request may still be running, so NexGenVideo will not retry it automatically."
            )
        }
        // A server error or timeout says nothing about whether the job started; only a 4xx is a rejection.
        if response.status >= 500 || response.status == 408 {
            throw SubmissionOutcomeUnknownError(
                ledgerRequestID: "unknown-\(UUID().uuidString)",
                message: "fal.ai answered the submission with HTTP \(response.status). The request may still be running, so NexGenVideo will not retry it automatically."
            )
        }
        let json = Self.parse(response.data)
        try Self.throwIfError(response, request: request, operation: "submit", endpoint: endpoint, json: json)
        guard let requestId = json?["request_id"] as? String else {
            throw SubmissionAcknowledgedError(
                ledgerRequestID: "missing-request-id",
                message: "fal submit succeeded without a request_id"
            )
        }
        guard Self.isRequestIDSegment(requestId) else {
            throw SubmissionAcknowledgedError(
                ledgerRequestID: "unusable-\(requestId.utf8.count)-byte-request-id",
                message: "fal submit returned an unusable request_id"
            )
        }
        lifecycleByRequestID[requestId] = Self.lifecycleURLs(
            from: json,
            requestId: requestId,
            fallback: route
        )
        return requestId
    }

    struct SubmissionAcknowledgedError: LocalizedError, Sendable, ProviderRunEndReporting {
        let ledgerRequestID: String
        let message: String

        var errorDescription: String? { message }
        var providerRunEnded: Bool { false }
    }

    struct SubmissionOutcomeUnknownError: LocalizedError, Sendable, ProviderRunEndReporting {
        let ledgerRequestID: String
        let message: String

        var errorDescription: String? { message }
        var providerRunEnded: Bool { false }
    }

    /// The local run ended but fal did not confirm the cancellation; the request may still run.
    struct CancellationFailedError: LocalizedError, Sendable, ProviderRunEndReporting {
        let message: String

        var errorDescription: String? { message }
        var providerRunEnded: Bool { false }
    }

    /// Poll the queue until the job completes, then fetch and return the raw
    /// output JSON as `Data` for the caller to parse.
    func result(endpoint: String, requestId: String) async throws -> Data {
        let route = try Self.route(endpoint: endpoint)
        let lifecycle = try lifecycleByRequestID[requestId] ?? LifecycleURLs(
            status: route.lifecycleURL(requestId: requestId, suffix: "status"),
            response: route.lifecycleURL(requestId: requestId),
            cancel: route.lifecycleURL(requestId: requestId, suffix: "cancel")
        )
        let statusURL = lifecycle.status
        let resultURL = lifecycle.response
        let cancelURL = lifecycle.cancel
        defer { lifecycleByRequestID.removeValue(forKey: requestId) }

        let deadline = Date().addingTimeInterval(maxWaitSeconds)
        var invalidStatusResponses = 0
        var finalPollAvailable = true
        var providerReachedTerminalState = false
        var reportedFailure = false
        do {
            while true {
                try Task.checkCancellation()
                let statusRequest = makeRequest(url: statusURL, method: "GET", body: nil)
                let response = try await send(
                    statusRequest,
                    retryPolicy: Self.statusRetryPolicy,
                    deadline: deadline
                )
                let json = Self.parse(response.data)
                try Self.throwIfError(
                    response, request: statusRequest, operation: "status", endpoint: endpoint, json: json
                )
                guard let status = json?["status"] as? String, !status.isEmpty else {
                    invalidStatusResponses += 1
                    guard invalidStatusResponses < maxInvalidStatusResponses else {
                        throw GenerationBackendError.transport(
                            "fal.ai status returned no valid state after \(invalidStatusResponses) attempts for request \(Self.safeRequestID(requestId))"
                        )
                    }
                    finalPollAvailable = try await waitForNextPoll(
                        deadline: deadline,
                        finalPollAvailable: finalPollAvailable
                    )
                    continue
                }
                switch status {
                case "COMPLETED":
                    providerReachedTerminalState = true
                    // fal also completes a failed request and names its error here.
                    reportedFailure = Self.errorMessage(in: json) != nil || json?["error_type"] is String
                    invalidStatusResponses = 0
                    let resultRequest = makeRequest(url: resultURL, method: "GET", body: nil)
                    let resultResponse = try await send(
                        resultRequest,
                        retryPolicy: Self.resultRetryPolicy,
                        deadline: Date().addingTimeInterval(30)
                    )
                    try Self.throwIfError(
                        resultResponse, request: resultRequest, operation: "result", endpoint: endpoint,
                        json: Self.parse(resultResponse.data)
                    )
                    return resultResponse.data
                case "IN_QUEUE", "IN_PROGRESS":
                    invalidStatusResponses = 0
                    ProviderStatusSignal.confirmRunning()
                    finalPollAvailable = try await waitForNextPoll(
                        deadline: deadline,
                        finalPollAvailable: finalPollAvailable
                    )
                case "FAILED", "ERROR", "CANCELLED":
                    providerReachedTerminalState = true
                    let detail = Self.errorMessage(in: json) ?? "provider reported failure"
                    throw ProviderRunEndedError(
                        message: "fal.ai generation failed for \(route.application), request \(Self.safeRequestID(requestId)): \(detail)"
                    )
                default:
                    invalidStatusResponses += 1
                    guard invalidStatusResponses < maxInvalidStatusResponses else {
                        throw GenerationBackendError.transport(
                            "fal.ai status returned unsupported state '\(status)' after \(invalidStatusResponses) attempts for \(route.application), request \(Self.safeRequestID(requestId))"
                        )
                    }
                    finalPollAvailable = try await waitForNextPoll(
                        deadline: deadline,
                        finalPollAvailable: finalPollAvailable
                    )
                }
            }
        } catch is DeadlineExceeded {
            if GenerationBatchExecutionLifetime.current?.isAbandoned == true { throw CancellationError() }
            let message =
                "fal.ai generation timed out for \(route.application), request \(Self.safeRequestID(requestId))"
            guard !providerReachedTerminalState else {
                throw ProviderRunEndedError(message: message, resultUnread: !reportedFailure)
            }
            let error = await abandonmentError(
                message,
                cancelURL: cancelURL
            )
            throw error
        } catch is CancellationError {
            if GenerationBatchExecutionLifetime.current?.isAbandoned == true { throw CancellationError() }
            guard !providerReachedTerminalState else {
                throw ProviderRunEndedError(message: "Generation cancelled.", resultUnread: !reportedFailure)
            }
            if let warning = await cancellationFailureWarning(url: cancelURL) {
                throw CancellationFailedError(
                    message: "fal.ai generation was cancelled locally. \(warning)"
                )
            }
            throw CancellationError()
        } catch {
            if GenerationBatchExecutionLifetime.current?.isAbandoned == true { throw CancellationError() }
            if error is ProviderRunEndedError { throw error }
            guard !providerReachedTerminalState else {
                throw ProviderRunEndedError(message: error.localizedDescription,
                    resultUnread: !reportedFailure && Self.canReadResultAgain(after: error))
            }
            if let warning = await cancellationFailureWarning(url: cancelURL) {
                throw CancellationFailedError(
                    message: "\(error.localizedDescription) \(warning)"
                )
            }
            throw error
        }
    }

    /// Only a rejection of this very request is final; access, rate and server errors can pass.
    private static func canReadResultAgain(after error: any Error) -> Bool {
        guard let error = error as? GenerationBackendError, case .api(let status, _, _) = error else { return true }
        return status >= 500 || [401, 403, 408, 429].contains(status)
    }

    /// One status read for a queued request, and its result once it completed; never retries or cancels.
    func status(endpoint: String, requestId: String) async throws -> ProviderRunStatus {
        let url = try Self.route(endpoint: endpoint).lifecycleURL(requestId: requestId, suffix: "status")
        let request = makeRequest(url: url, method: "GET", body: nil)
        let response = try await send(request)
        let json = Self.parse(response.data)
        try Self.throwIfError(response, request: request, operation: "status", endpoint: endpoint, json: json)
        guard let state = json?["status"] as? String else {
            throw GenerationBackendError.transport("fal.ai returned no usable request status.")
        }
        switch state {
        case "COMPLETED":
            return try await completionStatus(endpoint: endpoint, requestId: requestId)
        case "FAILED", "ERROR", "CANCELLED":
            return .failed(Self.errorMessage(in: json) ?? "fal.ai reported the request as failed", nil)
        case "IN_QUEUE", "IN_PROGRESS":
            return .running
        default:
            throw GenerationBackendError.transport("fal.ai returned no usable request status.")
        }
    }

    /// fal states a refusal or a model error only in the result of a completed request.
    private func completionStatus(endpoint: String, requestId: String) async throws -> ProviderRunStatus {
        let url = try Self.route(endpoint: endpoint).lifecycleURL(requestId: requestId)
        let request = makeRequest(url: url, method: "GET", body: nil)
        let response = try await send(request)
        let json = Self.parse(response.data)
        do {
            try Self.throwIfError(response, request: request, operation: "result", endpoint: endpoint, json: json)
            return .completed(nil)
        } catch {
            if let refusal = GenerationService.contentRefusal(in: error) { return .refused(refusal, error.localizedDescription, nil) }
            // Without fal's typed error, an access or server failure says nothing about the request itself.
            let typed = json?["detail"] is [[String: Any]] || json?["error_type"] is String
            guard typed || (response.status < 500 && ![401, 403, 408, 429].contains(response.status)) else { throw error }
            return .failed(error.localizedDescription, nil)
        }
    }

    struct Route: Sendable, Equatable {
        let endpoint: String
        let application: String
        let submitURL: URL

        fileprivate init(endpoint: String, application: String, submitURL: URL) {
            self.endpoint = endpoint
            self.application = application
            self.submitURL = submitURL
        }

        func lifecycleURL(requestId: String, suffix: String? = nil) throws -> URL {
            guard FalClient.isRequestIDSegment(requestId) else {
                throw GenerationBackendError.transport("Invalid fal request id")
            }
            var value = "\(FalClient.queueBase)/\(application)/requests/\(requestId)"
            if let suffix { value += "/\(suffix)" }
            guard let url = URL(string: value) else {
                throw GenerationBackendError.transport("Invalid fal lifecycle URL")
            }
            return url
        }
    }

    private struct LifecycleURLs: Sendable {
        let status: URL
        let response: URL
        let cancel: URL
    }

    private static func lifecycleURLs(
        from response: [String: Any]?,
        requestId: String,
        fallback route: Route
    ) -> LifecycleURLs? {
        guard let response,
              let fallbackStatus = try? route.lifecycleURL(requestId: requestId, suffix: "status"),
              let fallbackResponse = try? route.lifecycleURL(requestId: requestId),
              let fallbackCancel = try? route.lifecycleURL(requestId: requestId, suffix: "cancel")
        else { return nil }
        let status = validatedLifecycleURL(
            response["status_url"] as? String,
            requestId: requestId
        ) ?? fallbackStatus
        let result = validatedLifecycleURL(
            response["response_url"] as? String,
            requestId: requestId
        ) ?? fallbackResponse
        let cancel = validatedLifecycleURL(
            response["cancel_url"] as? String,
            requestId: requestId
        ) ?? fallbackCancel
        return LifecycleURLs(status: status, response: result, cancel: cancel)
    }

    private static func validatedLifecycleURL(_ raw: String?, requestId: String) -> URL? {
        guard let raw,
              let url = URL(string: raw),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "queue.fal.run",
              url.user == nil,
              url.password == nil,
              url.fragment == nil,
              url.pathComponents.contains(requestId)
        else { return nil }
        return url
    }

    /// fal endpoint ids are `owner/app[/submit-path]`. The submit path selects an operation such as
    /// `edit` or `image-to-video`, but queue lifecycle calls belong to the owning app and must drop it.
    /// `workflows` and `comfy` are fal namespaces, so their owning app spans three segments.
    static func route(endpoint: String) throws -> Route {
        guard endpoint == endpoint.trimmingCharacters(in: .whitespacesAndNewlines),
              !endpoint.hasPrefix("/"), !endpoint.hasSuffix("/"),
              !endpoint.contains("//"), !endpoint.contains("?") && !endpoint.contains("#")
        else {
            throw GenerationBackendError.transport("Invalid fal endpoint: \(endpoint)")
        }
        let parts = endpoint.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let rootCount = ["workflows", "comfy"].contains(parts.first ?? "") ? 3 : 2
        guard parts.count >= rootCount,
              parts.allSatisfy(Self.isEndpointSegment)
        else {
            throw GenerationBackendError.transport("Invalid fal endpoint: \(endpoint)")
        }
        guard let submitURL = URL(string: "\(queueBase)/\(endpoint)") else {
            throw GenerationBackendError.transport("Invalid fal endpoint: \(endpoint)")
        }
        return Route(
            endpoint: endpoint,
            application: parts.prefix(rootCount).joined(separator: "/"),
            submitURL: submitURL
        )
    }

    private static func isEndpointSegment(_ value: String) -> Bool {
        !value.isEmpty
            && value != "."
            && value != ".."
            && value.utf8.count <= 1_024
            && value.utf8.allSatisfy {
                isASCIIAlphaNumeric($0) || [45, 46, 95, 126].contains($0)
            }
    }

    private static func isUsableCatalogEndpointID(_ endpoint: String) -> Bool {
        return (try? route(endpoint: endpoint)) != nil
    }

    private static func isRequestIDSegment(_ value: String) -> Bool {
        !value.isEmpty
            && value != "."
            && value != ".."
            && value.utf8.count <= 1_024
            && value.utf8.allSatisfy {
                isASCIIAlphaNumeric($0)
                    || [33, 36, 38, 39, 40, 41, 42, 43, 44, 45, 46, 58, 59, 61, 64, 95, 126]
                        .contains($0)
            }
    }

    private static func isASCIIAlphaNumeric(_ byte: UInt8) -> Bool {
        (byte >= 48 && byte <= 57)
            || (byte >= 65 && byte <= 90)
            || (byte >= 97 && byte <= 122)
    }

    private static func safeRequestID(_ value: String) -> String {
        isRequestIDSegment(value) ? value : "<invalid>"
    }

    private func waitForNextPoll(
        deadline: Date,
        finalPollAvailable: Bool
    ) async throws -> Bool {
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else { throw DeadlineExceeded() }
        let remainingNanoseconds = UInt64(remaining * 1_000_000_000)
        guard pollIntervalNanoseconds < remainingNanoseconds else {
            guard finalPollAvailable else {
                try await Task.sleep(nanoseconds: remainingNanoseconds)
                throw DeadlineExceeded()
            }
            let requestBudget = min(remainingNanoseconds, 1_000_000_000)
            try await Task.sleep(nanoseconds: remainingNanoseconds - requestBudget)
            return false
        }
        try await Task.sleep(nanoseconds: pollIntervalNanoseconds)
        return finalPollAvailable
    }

    private func abandonmentError(
        _ message: String,
        cancelURL: URL
    ) async -> any Error {
        guard let warning = await cancellationFailureWarning(url: cancelURL) else {
            return GenerationBackendError.transport(message)
        }
        return CancellationFailedError(message: "\(message) \(warning)")
    }

    private func cancellationFailureWarning(url: URL) async -> String? {
        guard let failure = await cancelIndependently(url: url) else { return nil }
        let detail: String
        switch failure {
        case .response(let status, let message):
            detail = "HTTP \(status): \(message)"
        case .transport(let message):
            detail = message
        }
        return "fal.ai provider cancellation failed at \(Self.safeLocation(url)): \(detail). "
            + "The request may still be running and may incur charges."
    }

    private func cancelIndependently(url: URL) async -> CancellationFailure? {
        guard GenerationBatchExecutionLifetime.current?.isAbandoned != true else { return nil }
        let cancellation = Task.detached { [self] in
            await cancel(url: url)
        }
        return await cancellation.value
    }

    private enum CancellationFailure: Sendable {
        case response(status: Int, message: String)
        case transport(String)
    }

    private func cancel(url: URL) async -> CancellationFailure? {
        let request = makeRequest(url: url, method: "PUT", body: nil, timeoutInterval: 3)
        do {
            let response = try await send(request)
            guard response.status >= 400 else { return nil }
            let message = Self.errorMessage(in: Self.parse(response.data)) ?? "fal request failed"
            return .response(status: response.status, message: message)
        } catch {
            return .transport(error.localizedDescription)
        }
    }

    private func makeRequest(
        url: URL,
        method: String,
        body: Data?,
        timeoutInterval: TimeInterval? = nil
    ) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Key \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        if let timeoutInterval {
            req.timeoutInterval = max(0.1, min(timeoutInterval, 30))
        }
        return req
    }

    private struct Response {
        let data: Data
        let status: Int
        let url: URL?
        let retryAfterNanoseconds: UInt64?
    }

    private struct ModelCatalogPage: Decodable {
        struct Model: Decodable {
            let endpointId: String

            private enum CodingKeys: String, CodingKey {
                case endpointId = "endpoint_id"
            }
        }

        let models: [Model]
        let nextCursor: String?
        let hasMore: Bool?

        private enum CodingKeys: String, CodingKey {
            case models
            case nextCursor = "next_cursor"
            case hasMore = "has_more"
        }
    }

    private struct RetryPolicy {
        let maxRetries: Int
        let statusCodes: Set<Int>
        /// Hands back the response instead of sleeping out a Retry-After the deadline cannot cover.
        var returnsOnRetryAfterPastDeadline = false
    }

    private struct DeadlineExceeded: Error {}

    private func send(
        _ request: URLRequest,
        retryPolicy: RetryPolicy? = nil,
        deadline: Date? = nil
    ) async throws -> Response {
        var attempt = 0
        while true {
            do {
                try Self.checkDeadline(deadline)
                var request = request
                if let deadline {
                    request.timeoutInterval = max(
                        1,
                        min(30, min(request.timeoutInterval, deadline.timeIntervalSinceNow))
                    )
                }
                let (data, response) = try await session.data(for: request)
                let http = response as? HTTPURLResponse
                let result = Response(
                    data: data,
                    status: http?.statusCode ?? 0,
                    url: http?.url,
                    retryAfterNanoseconds: Self.retryAfterNanoseconds(from: http)
                )
                if let retryPolicy,
                   attempt < retryPolicy.maxRetries,
                   retryPolicy.statusCodes.contains(result.status) {
                    if retryPolicy.returnsOnRetryAfterPastDeadline, let deadline,
                       let retryAfter = result.retryAfterNanoseconds,
                       Double(retryAfter) / 1_000_000_000 >= deadline.timeIntervalSinceNow {
                        return result
                    }
                    try await waitBeforeRetry(
                        attempt: attempt,
                        minimumDelayNanoseconds: result.retryAfterNanoseconds,
                        deadline: deadline
                    )
                    attempt += 1
                    continue
                }
                return result
            } catch is DeadlineExceeded {
                throw DeadlineExceeded()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                if let retryPolicy,
                   attempt < retryPolicy.maxRetries,
                   Self.isRetryableTransportError(error) {
                    try await waitBeforeRetry(
                        attempt: attempt,
                        minimumDelayNanoseconds: nil,
                        deadline: deadline
                    )
                    attempt += 1
                    continue
                }
                throw GenerationBackendError.transport(
                    "fal.ai \(request.httpMethod ?? "request") \(Self.safeLocation(request.url)) failed: "
                        + error.localizedDescription
                )
            }
        }
    }

    private func waitBeforeRetry(
        attempt: Int,
        minimumDelayNanoseconds: UInt64?,
        deadline: Date?
    ) async throws {
        let multiplier = UInt64(1 << min(attempt, 5))
        let multiplied = retryBaseDelayNanoseconds.multipliedReportingOverflow(by: multiplier)
        let baseDelay = multiplied.overflow
            ? 30_000_000_000
            : min(multiplied.partialValue, 30_000_000_000)
        let jitteredDelay = baseDelay == 0
            ? 0
            : UInt64(Double(baseDelay) * Double.random(in: 0.75...1.25))
        let delay = max(jitteredDelay, minimumDelayNanoseconds ?? 0)
        if let deadline {
            try await sleep(delay, boundedBy: deadline)
        } else {
            try await Task.sleep(nanoseconds: delay)
        }
    }

    private func sleep(_ nanoseconds: UInt64, boundedBy deadline: Date) async throws {
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else { throw DeadlineExceeded() }
        let remainingNanoseconds = UInt64(remaining * 1_000_000_000)
        guard nanoseconds < remainingNanoseconds else {
            try await Task.sleep(nanoseconds: remainingNanoseconds)
            throw DeadlineExceeded()
        }
        try await Task.sleep(nanoseconds: nanoseconds)
    }

    private static func checkDeadline(_ deadline: Date?) throws {
        if let deadline, Date() >= deadline { throw DeadlineExceeded() }
    }

    private static func isRetryableTransportError(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        return [
            .timedOut,
            .cannotFindHost,
            .cannotConnectToHost,
            .networkConnectionLost,
            .dnsLookupFailed,
            .notConnectedToInternet,
        ].contains(code)
    }

    private static func retryAfterNanoseconds(from response: HTTPURLResponse?) -> UInt64? {
        guard let raw = response?.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        if let seconds = Double(raw) {
            return nanoseconds(seconds: seconds)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"
        guard let date = formatter.date(from: raw) else { return nil }
        return nanoseconds(seconds: max(0, date.timeIntervalSinceNow))
    }

    private static func nanoseconds(seconds: Double) -> UInt64? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        return UInt64((min(seconds, 86_400) * 1_000_000_000).rounded(.up))
    }

    private static func parse(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func throwIfError(
        _ response: Response,
        request: URLRequest,
        operation: String,
        endpoint: String? = nil,
        json: [String: Any]?
    ) throws {
        guard response.status >= 400 else { return }
        let reason = errorMessage(in: json) ?? "fal request failed"
        let method = request.httpMethod ?? "request"
        let location = safeLocation(response.url ?? request.url)
        let message = "fal.ai \(operation) \(method) \(location) returned HTTP \(response.status): \(reason)"
        if let endpoint, let refusal = ProviderContentRefusal.fal(json, endpoint: endpoint) {
            throw ProviderRunEndedError(message: message, contentRefusal: refusal)
        }
        throw GenerationBackendError.api(status: response.status, code: "\(response.status)", message: message)
    }

    private static func safeLocation(_ url: URL?) -> String {
        guard let url else { return "<invalid URL>" }
        return (url.host ?? "") + url.path
    }

    /// Pull a human-readable message out of common fal error shapes.
    private static func errorMessage(in json: [String: Any]?) -> String? {
        guard let json else { return nil }
        if let s = json["error"] as? String { return s }
        if let dict = json["error"] as? [String: Any], let m = dict["message"] as? String { return m }
        if let detail = json["detail"] as? String { return detail }
        if let details = json["detail"] as? [[String: Any]],
           let first = details.first, let m = first["msg"] as? String { return m }
        return nil
    }
}

// MARK: - Runtime catalog discovery

extension FalClient {
    static let discoveryCategories = [
        "text-to-image", "image-to-image", "text-to-video", "image-to-video", "video-to-video",
        "audio-to-video", "text-to-speech", "text-to-audio", "audio-to-audio", "speech-to-speech",
        "video-to-audio",
    ]
    static let findBatchLimit = 50
    static let maxDiscoveryPagesPerCategory = 20
    private static let maxFindPages = 5

    /// One pass: its findings and the rate-limit budget its waits draw from.
    private struct DiscoveryRun {
        var discovery: FalCatalogDiscovery
        let onRateLimitWait: @Sendable (TimeInterval) -> Void
        var waited: TimeInterval = 0
        var consecutiveRateLimits = 0
        var rateLimitExhausted = false
        /// Controls that did not answer, keyed by schema expansion; each mode skips only its own.
        var silentControls: [Bool: Set<String>] = [:]
        /// A control that answered, keyed by schema expansion, proves later all-404 batches of that mode.
        var answeringControls: [Bool: String] = [:]
    }

    /// Lists, looks up unlisted ids, then reads changed schemas; skips what `previous` finished.
    func discoverCatalog(
        knownEndpointIDs: [String],
        cachedContracts: [String: FalEndpointContract] = [:],
        cachedUnusableSchemas: [String: FalUnusableSchema] = [:],
        resuming previous: FalCatalogDiscovery? = nil,
        categories: [String] = FalClient.discoveryCategories,
        now: Date = Date(),
        onRateLimitWait: @escaping @Sendable (TimeInterval) -> Void = { _ in }
    ) async throws -> FalCatalogDiscovery {
        var run = DiscoveryRun(discovery: previous?.resumed() ?? FalCatalogDiscovery(), onRateLimitWait: onRateLimitWait)
        for category in categories where !run.discovery.listedCategories.contains(category) {
            guard try await listCategory(category, now: now, run: &run) else {
                let open = categories.filter { !run.discovery.listedCategories.contains($0) }
                return Self.stopped(run, listings: open, lookups: nil, schemas: nil)
            }
        }
        var requested = Set(run.discovery.liveEndpoints.keys)
            .union(run.discovery.lookedUpEndpointIDs)
            .union(run.discovery.missingEndpointIDs)
        var unlisted: [String] = []
        for id in knownEndpointIDs where (try? Self.route(endpoint: id)) != nil && requested.insert(id).inserted {
            unlisted.append(id)
        }
        for batch in Self.batches(unlisted) {
            guard try await lookUp(batch, expandSchema: false, now: now, run: &run) else {
                let open = unlisted.filter {
                    !run.discovery.lookedUpEndpointIDs.contains($0) && !run.discovery.missingEndpointIDs.contains($0)
                }
                return Self.stopped(run, listings: [], lookups: open.count, schemas: nil)
            }
        }
        var needsSchema: [String] = []
        for id in run.discovery.liveEndpoints.keys.sorted() where Self.lacksSchema(id, in: run.discovery) {
            if let updatedAt = run.discovery.liveEndpoints[id]?.updatedAt {
                if let cached = cachedContracts[id], cached.metadata.updatedAt == updatedAt {
                    run.discovery.contracts[id] = cached
                    continue
                }
                if let unusable = cachedUnusableSchemas[id], unusable.updatedAt == updatedAt {
                    run.discovery.unusableSchemas[id] = unusable
                    continue
                }
            }
            needsSchema.append(id)
        }
        var pending = needsSchema
        while !pending.isEmpty {
            let batch = Array(pending.prefix(Self.findBatchLimit))
            guard try await lookUp(batch, expandSchema: true, now: now, run: &run) else {
                let open = needsSchema.filter { Self.lacksSchema($0, in: run.discovery) }
                return Self.stopped(run, listings: [], lookups: 0, schemas: open.count)
            }
            pending = Array(pending.dropFirst(batch.count)).filter { Self.lacksSchema($0, in: run.discovery) }
        }
        return run.discovery
    }

    static func batches(_ ids: [String], size: Int = FalClient.findBatchLimit) -> [[String]] {
        let width = max(1, size)
        return stride(from: 0, to: ids.count, by: width).map { Array(ids[$0..<min($0 + width, ids.count)]) }
    }

    private static func remainingWork(listings: [String], lookups: Int?, schemas: Int?) -> String {
        var parts: [String] = []
        if listings.count > 3 {
            parts.append("\(listings.count) category listings")
        } else if !listings.isEmpty {
            parts.append("the " + joined(listings) + (listings.count == 1 ? " listing" : " listings"))
        }
        switch lookups {
        case nil: parts.append("endpoint lookups")
        case let count? where count > 0: parts.append(count == 1 ? "1 endpoint lookup" : "\(count) endpoint lookups")
        default: break
        }
        switch schemas {
        case nil: parts.append("model schemas")
        case let count? where count > 0: parts.append(count == 1 ? "1 model schema" : "\(count) model schemas")
        default: break
        }
        return parts.isEmpty ? "part of the catalog" : joined(parts)
    }

    private static func joined(_ items: [String]) -> String {
        guard let last = items.last, items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + last
    }

    private static func lacksSchema(_ id: String, in discovery: FalCatalogDiscovery) -> Bool {
        discovery.liveEndpoints[id] != nil && discovery.contracts[id] == nil && discovery.unusableSchemas[id] == nil
    }

    /// A pass out of rate-limit budget names what is missing; a timeout already said why.
    private static func stopped(
        _ run: DiscoveryRun,
        listings: [String],
        lookups: Int?,
        schemas: Int?
    ) -> FalCatalogDiscovery {
        var discovery = run.discovery
        if run.rateLimitExhausted {
            discovery.markStopped(
                "fal.ai kept limiting requests, so the refresh stopped. Not refreshed: "
                    + remainingWork(listings: listings, lookups: lookups, schemas: schemas)
                    + ". Choose Refresh models to continue from here."
            )
        }
        return discovery
    }

    private enum DiscoveryFetch {
        case ok(Data)
        case notFound
        case rateLimited
        case timedOut
        case failed(String)
    }

    /// A 429 waits out Retry-After or the backoff, then resends, until the pass budget is spent.
    private func discoveryGET(_ query: [URLQueryItem], run: inout DiscoveryRun) async throws -> DiscoveryFetch {
        var components = URLComponents(string: "https://api.fal.ai/v1/models")!
        components.queryItems = query
        guard let url = components.url else { return .failed("the model-catalog URL is invalid") }
        let request = makeRequest(url: url, method: "GET", body: nil)
        while true {
            let response: Response
            do {
                response = try await send(
                    request,
                    retryPolicy: Self.discoveryRetryPolicy,
                    deadline: Date().addingTimeInterval(discoveryRequestSeconds)
                )
            } catch {
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                if error is DeadlineExceeded { return .timedOut }
                return .failed(error.localizedDescription)
            }
            if response.status == 429 {
                let retryAfter = response.retryAfterNanoseconds.map { Double($0) / 1_000_000_000 }
                guard let delay = discoveryPacing.delay(
                    retryAfter: retryAfter,
                    consecutive: run.consecutiveRateLimits,
                    waited: run.waited
                ) else {
                    run.rateLimitExhausted = true
                    return .rateLimited
                }
                run.consecutiveRateLimits += 1
                run.waited += delay
                run.onRateLimitWait(delay)
                try await discoveryPacing.sleep(delay)
                continue
            }
            run.consecutiveRateLimits = 0
            switch response.status {
            case 200..<300:
                return .ok(response.data)
            case 404:
                return .notFound
            case 401, 403:
                try Self.throwIfError(
                    response, request: request, operation: "model catalog", json: Self.parse(response.data)
                )
                return .failed("HTTP \(response.status)")
            default:
                return .failed("HTTP \(response.status)")
            }
        }
    }

    /// False when fal.ai throttled or stalled the pass, so no further request should be sent.
    private func listCategory(
        _ category: String,
        now: Date,
        run: inout DiscoveryRun
    ) async throws -> Bool {
        var cursor = run.discovery.listingCursors[category]
        var seenCursors = Set<String>()
        for pageNumber in 1...Self.maxDiscoveryPagesPerCategory {
            var query = [
                URLQueryItem(name: "category", value: category),
                URLQueryItem(name: "status", value: "active"),
                URLQueryItem(name: "limit", value: String(Self.catalogPageLimit)),
            ]
            if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
            let page: FalJSONValue
            switch try await discoveryGET(query, run: &run) {
            case .ok(let data):
                guard let document = try? JSONDecoder().decode(FalJSONValue.self, from: data),
                      document["models"]?.arrayValue != nil else {
                    run.discovery.markPartial("fal.ai returned an unreadable \(category) listing page.")
                    return true
                }
                page = document
            case .notFound:
                run.discovery.markPartial("fal.ai has no \(category) listing.")
                return true
            case .rateLimited:
                return false
            case .timedOut:
                run.discovery.markPartial("fal.ai did not answer the \(category) listing in time.")
                return false
            case .failed(let message):
                run.discovery.markPartial("The fal.ai \(category) listing failed: \(message)")
                return true
            }
            let items = page["models"]?.arrayValue ?? []
            var readable = 0
            for item in items {
                guard let endpoint = FalListedEndpoint(modelObject: item, fallbackCategory: category) else { continue }
                readable += 1
                guard !endpoint.isRetired(at: now), !endpoint.isTraining else { continue }
                run.discovery.liveEndpoints[endpoint.endpointID] = endpoint
            }
            if !items.isEmpty, readable == 0 {
                run.discovery.markPartial("fal.ai returned no readable endpoint on a \(category) listing page.")
                return true
            }
            var hasMore: Bool?
            if case .bool(let value)? = page["has_more"] { hasMore = value }
            if hasMore == false {
                run.discovery.finishListing(category)
                return true
            }
            let nextCursor = page["next_cursor"]?.stringValue.flatMap {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
            }
            guard let next = nextCursor else {
                if hasMore == true || items.count >= Self.catalogPageLimit {
                    run.discovery.markPartial("fal.ai did not say how to continue the \(category) listing.")
                } else {
                    run.discovery.finishListing(category)
                }
                return true
            }
            guard !items.isEmpty else {
                run.discovery.markPartial("fal.ai returned an empty \(category) listing page with a continuation.")
                return true
            }
            guard seenCursors.insert(next).inserted else {
                run.discovery.listingCursors[category] = nil
                run.discovery.markPartial("fal.ai repeated a \(category) listing cursor.")
                return true
            }
            guard pageNumber < Self.maxDiscoveryPagesPerCategory else {
                run.discovery.listingCursors[category] = nil
                run.discovery.markPartial(
                    "The \(category) listing exceeded \(Self.maxDiscoveryPagesPerCategory) pages."
                )
                return true
            }
            cursor = next
            run.discovery.listingCursors[category] = next
        }
        return true
    }

    /// An all-404 batch proves endpoints gone only once find mode still returns a live control endpoint.
    private func lookUp(
        _ batch: [String],
        expandSchema: Bool,
        now: Date,
        run: inout DiscoveryRun
    ) async throws -> Bool {
        var notFound: [String] = []
        let proceed = try await find(batch, expandSchema: expandSchema, now: now, notFound: &notFound, run: &run)
        guard proceed, !notFound.isEmpty else { return proceed }
        if notFound.count == batch.count {
            let requested = Set(batch)
            let silent = run.silentControls[expandSchema, default: []]
            let live = run.discovery.liveEndpoints
            var control = run.answeringControls[expandSchema]
            if let remembered = control, requested.contains(remembered) || live[remembered] == nil {
                control = nil
            }
            if control == nil {
                control = live.keys.sorted().first { !requested.contains($0) && !silent.contains($0) }
            }
            var answered = false
            if let control {
                var query = [URLQueryItem(name: "endpoint_id", value: control)]
                if expandSchema { query.append(URLQueryItem(name: "expand", value: "openapi-3.0")) }
                switch try await discoveryGET(query, run: &run) {
                case .ok(let data):
                    let document = try? JSONDecoder().decode(FalJSONValue.self, from: data)
                    for item in document?["models"]?.arrayValue ?? [] {
                        guard let endpoint = FalListedEndpoint(modelObject: item), endpoint.endpointID == control else {
                            continue
                        }
                        answered = true
                        if expandSchema { record(endpoint, item: item, expandSchema: true, now: now, into: &run.discovery) }
                    }
                case .rateLimited:
                    return false
                case .timedOut:
                    run.discovery.markPartial("fal.ai did not answer an endpoint lookup in time.")
                    return false
                case .notFound, .failed:
                    break
                }
            }
            run.answeringControls[expandSchema] = answered ? control : nil
            if let control, !answered { run.silentControls[expandSchema, default: []].insert(control) }
            guard answered else {
                run.discovery.markPartial("fal.ai answered 404 for every endpoint of a lookup.")
                return true
            }
        }
        for id in notFound {
            run.discovery.missingEndpointIDs.insert(id)
            run.discovery.liveEndpoints.removeValue(forKey: id)
        }
        return true
    }

    /// Find mode answers 404 for the whole batch when one id is unknown; halving isolates it.
    private func find(
        _ ids: [String],
        expandSchema: Bool,
        now: Date,
        notFound: inout [String],
        run: inout DiscoveryRun
    ) async throws -> Bool {
        guard !ids.isEmpty else { return true }
        var query = ids.map { URLQueryItem(name: "endpoint_id", value: $0) }
        if expandSchema { query.append(URLQueryItem(name: "expand", value: "openapi-3.0")) }
        var pending = Set(ids)
        var cursor: String?
        pages: for _ in 1...Self.maxFindPages {
            var pageQuery = query
            if let cursor { pageQuery.append(URLQueryItem(name: "cursor", value: cursor)) }
            switch try await discoveryGET(pageQuery, run: &run) {
            case .ok(let data):
                guard let document = try? JSONDecoder().decode(FalJSONValue.self, from: data),
                      let models = document["models"]?.arrayValue else {
                    run.discovery.markPartial("fal.ai returned an unreadable endpoint lookup.")
                    return true
                }
                for item in models {
                    guard let endpoint = FalListedEndpoint(modelObject: item),
                          pending.remove(endpoint.endpointID) != nil else { continue }
                    record(endpoint, item: item, expandSchema: expandSchema, now: now, into: &run.discovery)
                    if !expandSchema { run.discovery.lookedUpEndpointIDs.insert(endpoint.endpointID) }
                }
                var hasMore = false
                if case .bool(let value)? = document["has_more"] { hasMore = value }
                guard hasMore, !pending.isEmpty,
                      let next = document["next_cursor"]?.stringValue, !next.isEmpty, next != cursor else {
                    break pages
                }
                cursor = next
            case .notFound:
                guard cursor == nil else {
                    run.discovery.markPartial("fal.ai lost an endpoint lookup while paging it.")
                    return true
                }
                guard ids.count > 1 else {
                    notFound.append(ids[0])
                    return true
                }
                let middle = ids.count / 2
                guard try await find(
                    Array(ids[..<middle]), expandSchema: expandSchema, now: now, notFound: &notFound, run: &run
                ) else {
                    return false
                }
                return try await find(
                    Array(ids[middle...]), expandSchema: expandSchema, now: now, notFound: &notFound, run: &run
                )
            case .rateLimited:
                return false
            case .timedOut:
                run.discovery.markPartial("fal.ai did not answer an endpoint lookup in time.")
                return false
            case .failed(let message):
                run.discovery.markPartial("A fal.ai endpoint lookup failed: \(message)")
                return true
            }
        }
        if !pending.isEmpty {
            run.discovery.markPartial("fal.ai did not return \(pending.count) requested endpoint(s).")
        }
        return true
    }

    private func record(
        _ endpoint: FalListedEndpoint,
        item: FalJSONValue,
        expandSchema: Bool,
        now: Date,
        into discovery: inout FalCatalogDiscovery
    ) {
        let id = endpoint.endpointID
        guard !endpoint.isRetired(at: now), !endpoint.isTraining else {
            discovery.liveEndpoints.removeValue(forKey: id)
            return
        }
        guard expandSchema else {
            if endpoint.status == .active || endpoint.status == .deprecated {
                discovery.liveEndpoints[id] = endpoint
            }
            return
        }
        guard discovery.liveEndpoints[id] != nil else { return }
        do {
            discovery.contracts[id] = try FalEndpointContract(modelObject: item)
            discovery.unusableSchemas.removeValue(forKey: id)
        } catch {
            discovery.unusableSchemas[id] = FalUnusableSchema(
                updatedAt: endpoint.updatedAt,
                reason: "its OpenAPI schema is unusable (\(error))"
            )
        }
    }
}
