import Foundation

public enum ShotDeliveryModeV1: String, Codable, Sendable, Equatable {
    case providerVideo = "provider_video"
    case timelineAnimatedStill = "timeline_animated_still"
}

public enum ShotDeliveryModeResolverV1 {
    public static let timelineAnimatedStillModeID = "timeline_animated_still"

    public static func resolve(_ shot: ExecutionShotV1) -> ShotDeliveryModeV1? {
        guard shot.sourceMode != .imported else { return nil }
        guard let requirement = shot.generationRequirement else { return nil }
        if requirement.modalityID == "video" {
            return .providerVideo
        }
        if shot.sourceMode == .generated,
           requirement.modalityID == "image",
           requirement.modeIDs == [timelineAnimatedStillModeID],
           !requirement.requiresOutputAudio,
           requirement.sourceVideoAssetID == nil {
            return .timelineAnimatedStill
        }
        return nil
    }

    public static func stillShotIDs(in plan: ExecutionPlanV1) -> Set<String> {
        Set(plan.shots.compactMap {
            resolve($0) == .timelineAnimatedStill ? $0.id : nil
        })
    }
}

public struct StillImageDeliveryProofV1: Codable, Sendable, Equatable {
    public static let schemaVersion = "still-image-delivery-proof/v1"

    public let schema: String
    public let shotID: String
    public let outputPath: String
    public let outputSHA256: String

    private enum CodingKeys: String, CodingKey {
        case schema
        case shotID = "shot_id"
        case outputPath = "output_path"
        case outputSHA256 = "output_sha256"
    }

    public init(shotID: String, outputPath: String, outputSHA256: String) {
        schema = Self.schemaVersion
        self.shotID = shotID
        self.outputPath = outputPath
        self.outputSHA256 = outputSHA256
    }
}

public enum TimelineAssemblyProofV1 {
    public enum Placement {
        public enum SourceKind: String, Codable, Sendable, Equatable {
            case video
            case stillImage = "still_image"
        }

        public struct Motion: Codable, Sendable, Equatable {
            public enum Kind: String, Codable, Sendable, Equatable {
                case kenBurnsZoom = "ken_burns_zoom"
            }

            public let kind: Kind
            public let startScale: Double
            public let endScale: Double

            private enum CodingKeys: String, CodingKey {
                case kind
                case startScale = "start_scale"
                case endScale = "end_scale"
            }

            public init(kind: Kind, startScale: Double, endScale: Double) {
                self.kind = kind
                self.startScale = startScale
                self.endScale = endScale
            }
        }
    }
}
