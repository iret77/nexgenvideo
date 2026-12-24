import Foundation

// Enum misses are omitted so the endpoint default applies, numbers are clamped; *RequestViolation reports both.
extension FalSchemaDialect {
    func imageInput(_ p: ImageGenerationParams, count: Int) -> [String: Any] {
        var input: [String: Any] = [:]
        if let prompt { input[prompt.key] = p.prompt }
        if count > 1, let imageCount, let value = Self.numericValue(Double(count), for: imageCount) {
            input[imageCount.key] = value
        }
        if let imageSize, let value = imageSizeValue(p) { input[imageSize.key] = value }
        Self.put(p.aspectRatio, into: &input, field: aspectRatio)
        Self.put(p.resolution, into: &input, field: resolution)
        Self.put(p.quality, into: &input, field: quality)
        Self.put(p.outputFormat, into: &input, field: outputFormat)
        Self.put(p.background, into: &input, field: background)
        if let outputCompression, let requested = p.outputCompression,
           let value = Self.numericValue(Double(requested), for: outputCompression) {
            input[outputCompression.key] = value
        }
        if let referenceImages {
            Self.put(p.imageURLs, into: &input, field: referenceImages)
        } else if let imageReference, let url = p.imageURLs.first {
            input[imageReference.key] = url
        }
        if let mask, let url = p.maskURL { input[mask.key] = url }
        return input
    }

    func videoInput(_ p: VideoGenerationParams) -> [String: Any] {
        var input: [String: Any] = [:]
        if let prompt { input[prompt.key] = p.prompt }
        if let duration, let value = encodedDuration(p.duration) { input[duration.key] = value }
        Self.put(p.aspectRatio, into: &input, field: aspectRatio)
        Self.put(p.resolution, into: &input, field: resolution)
        if let generateAudio { input[generateAudio.key] = p.generateAudio }
        if let startFrame, let url = startFrameURL(p) { input[startFrame.key] = url }
        if let endFrame, let url = p.endFrameURL { input[endFrame.key] = url }
        Self.put(p.referenceImageURLs, into: &input, field: referenceImages)
        Self.put(p.referenceVideoURLs, into: &input, field: referenceVideos)
        Self.put(p.referenceAudioURLs, into: &input, field: referenceAudios)
        if let referenceAudio, let url = p.referenceAudioURLs.first { input[referenceAudio.key] = url }
        if let sourceVideo, let url = p.sourceVideoURL { input[sourceVideo.key] = url }
        return input
    }

    func audioInput(_ p: AudioGenerationParams) -> [String: Any] {
        var input: [String: Any] = [:]
        if let prompt { input[prompt.key] = p.prompt }
        Self.put(p.voice, into: &input, field: voice)
        if let lyrics, let text = p.lyrics, !text.isEmpty { input[lyrics.key] = text }
        if let instrumental { input[instrumental.key] = p.instrumental }
        if let audioLength, let seconds = p.durationSeconds,
           let value = Self.numericValue(Double(seconds) * audioLengthScale, for: audioLength) {
            input[audioLength.key] = value
        }
        if let sourceVideo, let url = p.videoURL { input[sourceVideo.key] = url }
        return input
    }

    func upscaleInput(_ p: UpscaleGenerationParams) -> [String: Any] {
        var input: [String: Any] = [:]
        if let source = sourceVideo ?? sourceImage { input[source.key] = p.sourceURL }
        if let upscaleFactor, let factor = p.scaleFactor,
           let value = Self.numericValue(Double(factor), for: upscaleFactor) {
            input[upscaleFactor.key] = value
        }
        Self.put(p.targetResolution, into: &input, field: targetResolution)
        return input
    }

    func encodedDuration(_ requested: VideoDuration) -> Any? {
        guard let durationEncoding else { return nil }
        switch (durationEncoding, requested) {
        case (.tokens(_, let automatic), .automatic):
            guard let automatic else { return nil }
            return automatic
        case (.tokens(let seconds, _), .seconds(let value)):
            guard let token = seconds[value] else { return nil }
            return token
        case (.integerValues(let values), .seconds(let value)):
            guard values.contains(value) else { return nil }
            return value
        case (.integerRange(let low, let high), .seconds(let value)):
            return Swift.min(Swift.max(value, low), high)
        case (.numberRange(let low, let high), .seconds(let value)):
            return Swift.min(Swift.max(Double(value), low), high)
        case (.integerValues, .automatic), (.integerRange, .automatic), (.numberRange, .automatic):
            return nil
        }
    }

    func startFrameURL(_ p: VideoGenerationParams) -> String? {
        p.startFrameURL ?? (referenceImages == nil ? p.referenceImageURLs.first : nil)
    }

    // MARK: - Request checks

    func videoRequestViolation(_ p: VideoGenerationParams) -> String? {
        if let startFrame, startFrame.isRequired, startFrameURL(p) == nil { return missing(startFrame) }
        if let endFrame, endFrame.isRequired, p.endFrameURL == nil { return missing(endFrame) }
        if let sourceVideo, sourceVideo.isRequired, p.sourceVideoURL == nil { return missing(sourceVideo) }
        if p.startFrameURL != nil, startFrame == nil { return unsupported("a start frame") }
        if p.endFrameURL != nil, endFrame == nil { return unsupported("an end frame") }
        if p.sourceVideoURL != nil, sourceVideo == nil { return unsupported("a source video") }
        let ordinaryImageCount = referenceImages == nil && startFrame != nil && p.startFrameURL == nil
            ? Swift.max(0, p.referenceImageURLs.count - 1)
            : p.referenceImageURLs.count
        if let violation = countViolation(ordinaryImageCount, field: referenceImages, noun: "reference images") {
            return violation
        }
        if let violation = countViolation(p.referenceVideoURLs.count, field: referenceVideos, noun: "reference videos") {
            return violation
        }
        if referenceAudios != nil || referenceAudio == nil {
            if let violation = countViolation(p.referenceAudioURLs.count, field: referenceAudios, noun: "reference audios") {
                return violation
            }
        } else if p.referenceAudioURLs.count > 1 {
            return "\(endpointID) accepts at most 1 reference audio (got \(p.referenceAudioURLs.count))."
        }
        if durationEncoding != nil, !durationCapabilities.accepts(p.duration) {
            return unsupportedValue(
                model: endpointID, field: "duration",
                value: p.duration.displayLabel, allowed: durationCapabilities.validationLabels
            )
        }
        if let violation = choiceViolation(p.aspectRatio, field: aspectRatio, name: "aspect ratio") {
            return violation
        }
        return choiceViolation(p.resolution, field: resolution, name: "resolution")
    }

    func imageRequestViolation(_ p: ImageGenerationParams, count: Int) -> String? {
        let reference = referenceImages ?? imageReference
        if let reference, reference.isRequired, p.imageURLs.isEmpty { return missing(reference) }
        if !p.imageURLs.isEmpty, reference == nil { return unsupported("reference images") }
        if referenceImages == nil, imageReference != nil, p.imageURLs.count > 1 {
            return "\(endpointID) accepts at most 1 reference image (got \(p.imageURLs.count))."
        }
        if let violation = countViolation(p.imageURLs.count, field: referenceImages, noun: "reference images") {
            return violation
        }
        if p.maskURL != nil, mask == nil { return unsupported("an edit mask") }
        if count > maxImagesPerRequest {
            return "\(endpointID) supports at most \(maxImagesPerRequest) images per request (got \(count))."
        }
        if aspectRatio == nil, imageSize != nil, !p.aspectRatio.isEmpty, imageSizeValue(p) == nil {
            return unsupportedValue(
                model: endpointID, field: "aspect ratio", value: p.aspectRatio, allowed: surfacedAspectRatios
            )
        }
        if let violation = choiceViolation(p.aspectRatio, field: aspectRatio, name: "aspect ratio") {
            return violation
        }
        if let violation = choiceViolation(p.resolution, field: resolution, name: "resolution") {
            return violation
        }
        if let violation = choiceViolation(p.quality, field: quality, name: "quality") {
            return violation
        }
        if let violation = choiceViolation(p.background, field: background, name: "background") {
            return violation
        }
        return choiceViolation(p.outputFormat, field: outputFormat, name: "output format")
    }

    func audioRequestViolation(_ p: AudioGenerationParams) -> String? {
        if let sourceVideo, sourceVideo.isRequired, p.videoURL == nil { return missing(sourceVideo) }
        if p.videoURL != nil, sourceVideo == nil { return unsupported("a source video") }
        if let violation = choiceViolation(p.voice, field: voice, name: "voice") { return violation }
        guard let audioLength, let seconds = p.durationSeconds else { return nil }
        return rangeViolation(Double(seconds) * audioLengthScale, field: audioLength, name: "duration")
    }

    func upscaleRequestViolation(_ p: UpscaleGenerationParams) -> String? {
        if let violation = choiceViolation(p.targetResolution, field: targetResolution, name: "target resolution") {
            return violation
        }
        guard let upscaleFactor, let factor = p.scaleFactor else { return nil }
        if !upscaleFactor.property.enumValues.isEmpty {
            return choiceViolation(String(factor), field: upscaleFactor, name: "scale factor")
        }
        return rangeViolation(Double(factor), field: upscaleFactor, name: "scale factor")
    }

    private func missing(_ field: FalSchemaField) -> String {
        "\(endpointID) requires \(field.key)."
    }

    private func unsupported(_ input: String) -> String {
        "\(endpointID) does not accept \(input)."
    }

    private func countViolation(_ count: Int, field: FalSchemaField?, noun: String) -> String? {
        guard count > 0 else { return nil }
        guard let field else { return unsupported(noun) }
        if let maximum = field.property.maxItems, count > maximum {
            return "\(endpointID) accepts at most \(maximum) \(noun) (got \(count))."
        }
        if let minimum = field.property.minItems, count < minimum {
            return "\(endpointID) needs at least \(minimum) \(noun) (got \(count))."
        }
        return nil
    }

    private func choiceViolation(_ value: String?, field: FalSchemaField?, name: String) -> String? {
        guard let field, let value, !value.isEmpty, Self.choiceValue(value, for: field) == nil else { return nil }
        return unsupportedValue(model: endpointID, field: name, value: value, allowed: field.property.enumValues)
    }

    private func rangeViolation(_ value: Double, field: FalSchemaField, name: String) -> String? {
        let property = field.property
        let belowMinimum = property.minimum.map { value < $0 } ?? false
        let aboveMaximum = property.maximum.map { value > $0 } ?? false
        guard belowMinimum || aboveMaximum else { return nil }
        let bounds = [property.minimum, property.maximum].compactMap { $0 }.map { FalJSONScalar.number($0).text }
        return "\(endpointID) accepts \(name) \(bounds.joined(separator: "–")) in \(field.key) "
            + "(got \(FalJSONScalar.number(value).text))."
    }

    // MARK: - Value encoding

    private func imageSizeValue(_ p: ImageGenerationParams) -> Any? {
        guard let imageSizeEncoding else { return nil }
        let dimensions = p.resolution.flatMap { ImageModelConfig.parseWxH($0) }
        switch imageSizeEncoding {
        case .presets(let tokens, let automatic, let acceptsDimensions):
            if let automatic, p.aspectRatio == "auto" || p.resolution == "auto" { return automatic }
            if acceptsDimensions, let dimensions { return ["width": dimensions.0, "height": dimensions.1] }
            guard let token = tokens[p.aspectRatio] else { return nil }
            return token
        case .dimensions:
            guard let dimensions else { return nil }
            return ["width": dimensions.0, "height": dimensions.1]
        }
    }

    static func choiceValue(_ value: String, for field: FalSchemaField) -> Any? {
        guard !value.isEmpty else { return nil }
        let property = field.property
        if !property.enumValues.isEmpty, !property.enumValues.contains(value) { return nil }
        return typedValue(value, for: property)
    }

    static func numericValue(_ value: Double, for field: FalSchemaField) -> Any? {
        let property = field.property
        if !property.enumValues.isEmpty {
            let token = FalJSONScalar.number(value).text
            return property.enumValues.contains(token) ? typedValue(token, for: property) : nil
        }
        if property.types.contains(.integer) {
            guard var whole = wholeNumber(value, rounding: .toNearestOrAwayFromZero) else { return nil }
            if let low = wholeNumber(property.minimum, rounding: .up) { whole = Swift.max(whole, low) }
            if let high = wholeNumber(property.maximum, rounding: .down) { whole = Swift.min(whole, high) }
            return whole
        }
        if property.types.contains(.number) {
            var clamped = value
            if let low = property.minimum { clamped = Swift.max(clamped, low) }
            if let high = property.maximum { clamped = Swift.min(clamped, high) }
            return clamped
        }
        return property.accepts(.string) ? FalJSONScalar.number(value).text : nil
    }

    private static func typedValue(_ text: String, for property: FalSchemaProperty) -> Any? {
        if property.accepts(.string) { return text }
        if property.types.contains(.integer), let value = Int(text) { return value }
        if property.types.contains(.number), let value = Double(text) { return value }
        if property.types.contains(.boolean) { return text == "true" }
        return nil
    }

    private static func put(_ value: String?, into input: inout [String: Any], field: FalSchemaField?) {
        guard let field, let value, let encoded = choiceValue(value, for: field) else { return }
        input[field.key] = encoded
    }

    private static func put(_ urls: [String], into input: inout [String: Any], field: FalSchemaField?) {
        guard let field, !urls.isEmpty else { return }
        guard let maximum = field.property.maxItems else {
            input[field.key] = urls
            return
        }
        input[field.key] = Array(urls.prefix(Swift.max(0, maximum)))
    }
}

extension FalOutput {
    static func urls(from data: Data, media: FalOutputMedia) -> [String] {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        switch media {
        case .images(let key):
            let files = json[key] as? [[String: Any]] ?? []
            return files.compactMap { $0["url"] as? String }
        case .video(let key), .image(let key), .audio(let key):
            guard let file = json[key] as? [String: Any], let url = file["url"] as? String else { return [] }
            return [url]
        }
    }
}
