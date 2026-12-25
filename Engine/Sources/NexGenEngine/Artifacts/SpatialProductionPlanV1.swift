import Foundation

public struct SpatialVector3V1: Codable, Sendable, Equatable {
    public let x: Double
    public let y: Double
    public let z: Double

    public init(x: Double, y: Double, z: Double) {
        self.x = x
        self.y = y
        self.z = z
    }
}

public enum CameraAxisSideV1: String, Codable, Sendable, Equatable, CaseIterable {
    case negative
    case onAxis = "on_axis"
    case positive
    case intentionalCross = "intentional_cross"
}

public struct CameraPathKeyframeV1: Codable, Sendable, Equatable {
    public let timeSeconds: Double
    public let position: SpatialVector3V1
    public let lookAt: SpatialVector3V1

    private enum CodingKeys: String, CodingKey {
        case timeSeconds = "time_seconds"
        case position
        case lookAt = "look_at"
    }

    public init(timeSeconds: Double, position: SpatialVector3V1, lookAt: SpatialVector3V1) {
        self.timeSeconds = timeSeconds
        self.position = position
        self.lookAt = lookAt
    }
}

public struct CameraSetupV1: Codable, Sendable, Equatable {
    public let id: String
    public let locationID: String
    public let position: SpatialVector3V1
    public let orientationDegrees: SpatialVector3V1
    public let axisID: String
    public let axisSide: CameraAxisSideV1
    public let heightMeters: Double
    public let focalLengthMM: Double
    public let horizontalFOVDegrees: Double
    public let lookTarget: String
    public let path: [CameraPathKeyframeV1]
    public let deviationReason: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case locationID = "location_id"
        case position
        case orientationDegrees = "orientation_degrees"
        case axisID = "axis_id"
        case axisSide = "axis_side"
        case heightMeters = "height_meters"
        case focalLengthMM = "focal_length_mm"
        case horizontalFOVDegrees = "horizontal_fov_degrees"
        case lookTarget = "look_target"
        case path
        case deviationReason = "deviation_reason"
    }

    public init(
        id: String,
        locationID: String,
        position: SpatialVector3V1,
        orientationDegrees: SpatialVector3V1,
        axisID: String,
        axisSide: CameraAxisSideV1,
        heightMeters: Double,
        focalLengthMM: Double,
        horizontalFOVDegrees: Double,
        lookTarget: String,
        path: [CameraPathKeyframeV1],
        deviationReason: String? = nil
    ) {
        self.id = id
        self.locationID = locationID
        self.position = position
        self.orientationDegrees = orientationDegrees
        self.axisID = axisID
        self.axisSide = axisSide
        self.heightMeters = heightMeters
        self.focalLengthMM = focalLengthMM
        self.horizontalFOVDegrees = horizontalFOVDegrees
        self.lookTarget = lookTarget
        self.path = path
        self.deviationReason = deviationReason
    }
}

public struct SpatialLayoutV1: Codable, Sendable, Equatable {
    public let locationID: String
    public let widthMeters: Double
    public let depthMeters: Double
    public let heightMeters: Double
    public let setupIDs: [String]

    private enum CodingKeys: String, CodingKey {
        case locationID = "location_id"
        case widthMeters = "width_meters"
        case depthMeters = "depth_meters"
        case heightMeters = "height_meters"
        case setupIDs = "setup_ids"
    }

    public init(
        locationID: String,
        widthMeters: Double,
        depthMeters: Double,
        heightMeters: Double,
        setupIDs: [String]
    ) {
        self.locationID = locationID
        self.widthMeters = widthMeters
        self.depthMeters = depthMeters
        self.heightMeters = heightMeters
        self.setupIDs = setupIDs
    }
}

public enum BlockoutShapePrimitiveV1: String, Codable, Sendable, Equatable, CaseIterable {
    case box
    case cylinder
}

public struct BlockoutShapeV1: Codable, Sendable, Equatable {
    public let id: String
    public let entityID: String
    public let entityStateIDs: [String]
    public let locationID: String
    public let primitive: BlockoutShapePrimitiveV1
    public let center: SpatialVector3V1
    public let size: SpatialVector3V1
    public let headingDegrees: Double

    private enum CodingKeys: String, CodingKey {
        case id
        case entityID = "entity_id"
        case entityStateIDs = "entity_state_ids"
        case locationID = "location_id"
        case primitive
        case center
        case size
        case headingDegrees = "heading_degrees"
    }

    public init(
        id: String,
        entityID: String,
        entityStateIDs: [String],
        locationID: String,
        primitive: BlockoutShapePrimitiveV1,
        center: SpatialVector3V1,
        size: SpatialVector3V1,
        headingDegrees: Double
    ) {
        self.id = id
        self.entityID = entityID
        self.entityStateIDs = entityStateIDs
        self.locationID = locationID
        self.primitive = primitive
        self.center = center
        self.size = size
        self.headingDegrees = headingDegrees
    }
}

public enum BlockoutSourceModeV1: String, Codable, Sendable, Equatable, CaseIterable {
    case none
    case native
    case imported
}

public struct BlockoutRequestV1: Codable, Sendable, Equatable {
    public let mode: BlockoutSourceModeV1
    public let importedClipPath: String?
    public let width: Int
    public let height: Int
    public let fps: Int
    public let durationSeconds: Double

    private enum CodingKeys: String, CodingKey {
        case mode
        case importedClipPath = "imported_clip_path"
        case width
        case height
        case fps
        case durationSeconds = "duration_seconds"
    }

    public init(
        mode: BlockoutSourceModeV1,
        importedClipPath: String? = nil,
        width: Int,
        height: Int,
        fps: Int,
        durationSeconds: Double
    ) {
        self.mode = mode
        self.importedClipPath = importedClipPath
        self.width = width
        self.height = height
        self.fps = fps
        self.durationSeconds = durationSeconds
    }
}
