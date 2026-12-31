// Shared presets for editable project settings (used by the inspector's Format section).

enum AspectPreset: CaseIterable {
    case sixteenNine, nineByFourteen, nineSixteen, oneOne, fourThree, twoPointFourOne

    var label: String {
        switch self {
        case .sixteenNine: "16:9"
        case .nineByFourteen: "9:14"
        case .nineSixteen: "9:16"
        case .oneOne: "1:1"
        case .fourThree: "4:3"
        case .twoPointFourOne: "2.4:1"
        }
    }

    var width: Int {
        switch self {
        case .sixteenNine: 1920
        case .nineByFourteen: 1080
        case .nineSixteen: 1080
        case .oneOne: 1080
        case .fourThree: 1440
        case .twoPointFourOne: 2560
        }
    }

    var height: Int {
        switch self {
        case .sixteenNine: 1080
        case .nineByFourteen: 1680
        case .nineSixteen: 1920
        case .oneOne: 1080
        case .fourThree: 1080
        case .twoPointFourOne: 1080
        }
    }

    /// This aspect ratio at the current short edge, so a new ratio never changes the chosen resolution.
    func resolution(currentWidth: Int, currentHeight: Int) -> (width: Int, height: Int) {
        let scale = Double(min(currentWidth, currentHeight)) / Double(min(width, height))
        let even = { (edge: Int) in Int((Double(edge) * scale / 2).rounded()) * 2 }
        return (even(width), even(height))
    }

    /// Edges are whole pixels, so equal ratios can differ slightly.
    func matches(width: Int, height: Int) -> Bool {
        height > 0 && abs(Double(width) / Double(height) - Double(self.width) / Double(self.height)) < 0.01
    }
}

enum QualityPreset: CaseIterable {
    case hd720, fullHD, twoK, fourK

    var label: String {
        switch self {
        case .hd720: "720p"
        case .fullHD: "1080p"
        case .twoK: "2K"
        case .fourK: "4K"
        }
    }

    /// Scale resolution while preserving the current aspect ratio.
    func resolution(currentWidth: Int, currentHeight: Int) -> (width: Int, height: Int) {
        let target = shortEdge
        if currentWidth <= currentHeight {
            return (target, Int(Double(target) * Double(currentHeight) / Double(currentWidth)))
        }
        return (Int(Double(target) * Double(currentWidth) / Double(currentHeight)), target)
    }

    func matches(width: Int, height: Int) -> Bool {
        min(width, height) == shortEdge
    }

    /// A production offers what generation and the preferred video model deliver, because no upscale route follows. Larger sizes
    /// return with the approved Brief, where they only change the export. The current size always stays listed.
    static func offered(production: Bool, briefApproved: Bool, modelResolutions: [String]?, width: Int, height: Int) -> [QualityPreset] {
        guard production else { return allCases }
        let generated = allCases.filter { BriefResolutionBinding.resolution(width: $0.shortEdge, height: $0.shortEdge) != nil }
        let reached = generated.filter { preset in
            BriefResolutionBinding.resolution(width: preset.shortEdge, height: preset.shortEdge)
                .map { BriefResolutionBinding.shortfall($0, offered: modelResolutions) == nil } == true
        }
        let deliverable = reached.isEmpty ? generated : reached
        return allCases.filter { preset in
            deliverable.contains(preset) || preset.matches(width: width, height: height)
                || (briefApproved && !generated.contains(preset))
        }
    }

    private var shortEdge: Int {
        switch self {
        case .hd720: 720
        case .fullHD: 1080
        case .twoK: 1440
        case .fourK: 2160
        }
    }
}
