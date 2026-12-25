import Foundation
import NexGenEngine
import os

final class MusicvideoGenerationHTTP: URLProtocol, @unchecked Sendable {
    struct Request: Sendable { let method: String; let url: String; let body: Data }
    struct Response: Sendable { let method: String; let type: String; let bytes: Data }
    struct State: Sendable {
        var responses: [String: Response] = [:]
        var uploads: [String: Response] = [:]
        var requests: [Request] = []
        var unexpected: [String] = []
        var imageUploads: [Response] = []
        var imageSubmissions: [String: [Response]] = [:]
    }
    static let requestID = "simulated-fullflow-request"
    private static let state = OSAllocatedUnfairLock(initialState: State())
    static var requests: [Request] { state.withLock { $0.requests } }
    static var unexpectedRequests: [String] { state.withLock { $0.unexpected } }
    static var uploadedReference: Data? { requests.first(where: { $0.method == "PUT" && $0.url == "https://upload.invalid/stage.png" })?.body }
    /// Every staged reference image in upload order: stage.png, then stage-1.png and so on.
    static var uploadedReferences: [Data] {
        requests.filter { $0.method == "PUT" && $0.url.hasPrefix("https://upload.invalid/stage") && $0.url.hasSuffix(".png") }.map(\.body)
    }
    static func stageName(_ index: Int) -> String { index == 0 ? "stage.png" : "stage-\(index).png" }
    static var uploadedTimingAudio: Data? { requests.first(where: { $0.method == "PUT" && $0.url == "https://upload.invalid/phrase.wav" })?.body }
    static var submittedPrompt: String? {
        guard let body = requests.first(where: { $0.url.hasPrefix("https://queue.fal.run/") && $0.method == "POST" })?.body,
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        return json["prompt"] as? String
    }
    static func submittedEnvelopeMatches(duration: Int, timingAudio: Bool = false, imageCount: Int = 1) -> Bool {
        guard let body = requests.first(where: { $0.url.hasPrefix("https://queue.fal.run/") && $0.method == "POST" })?.body,
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return false }
        // Uploads run in parallel, so a staged name says nothing about the input position.
        return json["duration"] as? String == String(duration)
            && (json["image_urls"] as? [String])?.sorted() == (0..<imageCount).map { "https://media.invalid/" + stageName($0) }.sorted()
            && (timingAudio ? json["audio_urls"] as? [String] == ["https://media.invalid/phrase.wav"] : json["audio_urls"] == nil)
            && json["generate_audio"] as? Bool == false
            && json["resolution"] as? String == "720p"
    }
    static func clear() { state.withLock { $0 = State() } }
    /// A video submission with `imageCount` staged reference images, each with its own upload.
    static func install(endpoint: String, output: Data, imageCount: Int) throws {
        try install(endpoint: endpoint, output: output)
        try stageImages(imageCount)
    }
    static func installPerformance(endpoint: String, output: Data, imageCount: Int) throws {
        try installPerformance(endpoint: endpoint, output: output)
        try stageImages(imageCount)
    }
    private static func stageImages(_ count: Int) throws {
        guard count > 1 else { return }
        let uploads = try (0..<count).map { index in
            Response(method: "POST", type: "application/json", bytes: try JSONSerialization.data(withJSONObject: [
                "upload_url": "https://upload.invalid/" + stageName(index), "file_url": "https://media.invalid/" + stageName(index)]))
        }
        state.withLock {
            // Only the staged uploads answer: a further image initiation is unexpected.
            $0.responses.removeValue(forKey: "https://rest.fal.ai/storage/upload/initiate?storage_type=fal-cdn-v3")
            $0.uploads.removeValue(forKey: "image")
            $0.imageUploads = uploads
            for index in 0..<count {
                $0.responses["https://upload.invalid/" + stageName(index)] = Response(method: "PUT", type: "application/octet-stream", bytes: Data())
            }
        }
    }
    static func install(endpoint: String, output: Data) throws {
        let status = "https://queue.fal.run/bytedance/seedance-2.5/requests/\(requestID)/status"
        let response = "https://queue.fal.run/bytedance/seedance-2.5/requests/\(requestID)"
        func json(_ value: [String: Any], method: String = "GET") throws -> Response {
            Response(method: method, type: "application/json", bytes: try JSONSerialization.data(withJSONObject: value))
        }
        let responses: [String: Response] = [
            "https://rest.fal.ai/storage/upload/initiate?storage_type=fal-cdn-v3": try json([
                "upload_url": "https://upload.invalid/stage.png", "file_url": "https://media.invalid/stage.png"], method: "POST"),
            "https://upload.invalid/stage.png": Response(method: "PUT", type: "application/octet-stream", bytes: Data()),
            "https://queue.fal.run/\(endpoint)": try json(["request_id": requestID, "status_url": status, "response_url": response], method: "POST"),
            status: try json(["status": "COMPLETED"]),
            response: try json(["video": ["url": "https://media.invalid/fullflow.mov"]]),
            "https://media.invalid/fullflow.mov": Response(method: "GET", type: "video/quicktime", bytes: output),
        ]
        state.withLock { $0 = State(responses: responses) }
    }
    static func installPerformance(endpoint: String, output: Data) throws {
        try install(endpoint: endpoint, output: output)
        let image = Response(method: "POST", type: "application/json", bytes: try JSONSerialization.data(withJSONObject: [
            "upload_url": "https://upload.invalid/stage.png", "file_url": "https://media.invalid/stage.png"]))
        let audio = Response(method: "POST", type: "application/json", bytes: try JSONSerialization.data(withJSONObject: [
            "upload_url": "https://upload.invalid/phrase.wav", "file_url": "https://media.invalid/phrase.wav"]))
        state.withLock {
            $0.responses.removeValue(forKey: "https://rest.fal.ai/storage/upload/initiate?storage_type=fal-cdn-v3")
            $0.responses["https://upload.invalid/phrase.wav"] = Response(method: "PUT", type: "application/octet-stream", bytes: Data())
            $0.uploads = ["image": image, "audio": audio]
        }
    }
    static func installCover(endpoint: String, output: Data, count: Int = 1) throws {
        func json(_ value: [String: Any], method: String = "GET") throws -> Response {
            Response(method: method, type: "application/json", bytes: try JSONSerialization.data(withJSONObject: value))
        }
        var fixtures = State()
        for index in 0..<count {
            let suffix = count == 1 ? "" : "-\(index)"
            let id = requestID + suffix
            let response = "https://queue.fal.run/fal-ai/flux/requests/" + id
            let media = "https://media.invalid/cover" + suffix + ".png"
            fixtures.imageSubmissions["https://queue.fal.run/" + endpoint, default: []].append(
                try json(["request_id": id, "status_url": response + "/status", "response_url": response], method: "POST"))
            fixtures.responses[response + "/status"] = try json(["status": "COMPLETED"])
            fixtures.responses[response] = try json(["images": [["url": media, "content_type": "image/png"]]])
            fixtures.responses[media] = Response(method: "GET", type: "image/png", bytes: output)
        }
        let installedState = fixtures
        state.withLock { $0 = installedState }
    }

    static func installImageCatalog(textToImage: [String], imageToImage: [String]) throws {
        let responses = try Dictionary(uniqueKeysWithValues: [("text-to-image", textToImage), ("image-to-image", imageToImage)].map { category, ids in
            let body: [String: Any] = ["models": ids.map { ["endpoint_id": $0] }, "has_more": false]
            return ("https://api.fal.ai/v1/models?category=\(category)&status=active&limit=100",
                Response(method: "GET", type: "application/json", bytes: try JSONSerialization.data(withJSONObject: body)))
        })
        state.withLock { $0 = State(responses: responses) }
    }

    static func installFrameImage(endpoint: String, output: Data, referenceCount: Int) throws {
        guard referenceCount > 0 else { throw GateBlocked("The Frames fixture expects real submitted image references.") }
        let application = endpoint.split(separator: "/").prefix(2).joined(separator: "/")
        let response = "https://queue.fal.run/\(application)/requests/" + requestID
        func json(_ value: [String: Any], method: String = "GET") throws -> Response {
            Response(method: method, type: "application/json", bytes: try JSONSerialization.data(withJSONObject: value))
        }
        var responses: [String: Response] = [
            "https://queue.fal.run/" + endpoint: try json(["request_id": requestID,
                "status_url": response + "/status", "response_url": response], method: "POST"),
            response + "/status": try json(["status": "COMPLETED"]),
            response: try json(["images": [["url": "https://media.invalid/frame.png", "content_type": "image/png"]]]),
            "https://media.invalid/frame.png": Response(method: "GET", type: "image/png", bytes: output),
        ]
        let uploads = try (0..<referenceCount).map { index in
            let upload = "https://upload.invalid/frame-input-\(index).png"
            responses[upload] = Response(method: "PUT", type: "application/octet-stream", bytes: Data())
            return try json(["upload_url": upload, "file_url": "https://media.invalid/frame-input-\(index).png"], method: "POST")
        }
        let installedState = State(responses: responses, imageUploads: uploads)
        state.withLock { $0 = installedState }
    }
    static func installAudio(endpoint: String, output: Data) throws {
        let response = "https://queue.fal.run/native-audio/requests/" + requestID
        func json(_ value: [String: Any], method: String = "GET") throws -> Response {
            Response(method: method, type: "application/json", bytes: try JSONSerialization.data(withJSONObject: value))
        }
        let responses: [String: Response] = [
            "https://queue.fal.run/" + endpoint: try json(["request_id": requestID,
                "status_url": response + "/status", "response_url": response], method: "POST"),
            response + "/status": try json(["status": "COMPLETED"]),
            response: try json(["audio": ["url": "https://media.invalid/native-audio.wav", "content_type": "audio/wav"]]),
            "https://media.invalid/native-audio.wav": Response(method: "GET", type: "audio/wav", bytes: output),
        ]
        state.withLock { $0 = State(responses: responses) }
    }
    static func installUpscale(endpoint: String, output: Data) throws {
        let response = "https://queue.fal.run/fal-ai/clarity-upscaler/requests/" + requestID
        func json(_ value: [String: Any], method: String = "GET") throws -> Response {
            Response(method: method, type: "application/json", bytes: try JSONSerialization.data(withJSONObject: value))
        }
        let responses: [String: Response] = [
            "https://rest.fal.ai/storage/upload/initiate?storage_type=fal-cdn-v3": try json([
                "upload_url": "https://upload.invalid/stage.png", "file_url": "https://media.invalid/stage.png"], method: "POST"),
            "https://upload.invalid/stage.png": Response(method: "PUT", type: "application/octet-stream", bytes: Data()),
            "https://queue.fal.run/" + endpoint: try json(["request_id": requestID,
                "status_url": response + "/status", "response_url": response], method: "POST"),
            response + "/status": try json(["status": "COMPLETED"]),
            response: try json(["image": ["url": "https://media.invalid/upscale.png", "content_type": "image/png"]]),
            "https://media.invalid/upscale.png": Response(method: "GET", type: "image/png", bytes: output),
        ]
        state.withLock { $0 = State(responses: responses) }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url?.absoluteString ?? "missing URL"
        let method = request.httpMethod ?? "GET"
        let body = Self.body(request)
        let fixture = Self.state.withLock { state -> Response? in
            state.requests.append(Request(method: method, url: url, body: body))
            if method == "POST", state.imageSubmissions[url]?.isEmpty == false {
                return state.imageSubmissions[url]?.removeFirst()
            }
            if url == "https://rest.fal.ai/storage/upload/initiate?storage_type=fal-cdn-v3", method == "POST", !state.imageUploads.isEmpty,
               let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               (json["content_type"] as? String)?.hasPrefix("image/") == true { return state.imageUploads.removeFirst() }
            if url == "https://rest.fal.ai/storage/upload/initiate?storage_type=fal-cdn-v3", method == "POST", !state.uploads.isEmpty,
               let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               let type = json["content_type"] as? String,
               let response = state.uploads.removeValue(forKey: type.components(separatedBy: "/")[0]) { return response }
            guard let response = state.responses.removeValue(forKey: url), response.method == method else {
                state.unexpected.append(method + " " + url)
                return nil
            }
            return response
        }
        guard let fixture, let target = request.url,
              let response = HTTPURLResponse(url: target, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": fixture.type, "Content-Length": String(fixture.bytes.count)]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: fixture.bytes)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    private static func body(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data(), bytes = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&bytes, maxLength: bytes.count)
            guard count > 0 else { return data }
            data.append(contentsOf: bytes.prefix(count))
        }
    }
}
