// swift-tools-version: 6.2

import Foundation
import PackageDescription

let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let appResourceManifest = packageRoot
    .appendingPathComponent("Sources/NexGenVideo/Resources/AppResources.txt")
let appResourceEntries = try! String(contentsOf: appResourceManifest, encoding: .utf8)
    .split(whereSeparator: { $0.isNewline })
    .map(String.init)
let appResourceDestinations = appResourceEntries.map {
    URL(fileURLWithPath: $0).lastPathComponent
}
precondition(!appResourceEntries.isEmpty, "AppResources.txt must not be empty")
precondition(
    appResourceEntries.allSatisfy {
        !$0.hasPrefix("/") && !$0.split(separator: "/").contains("..")
    },
    "AppResources.txt entries must be project-relative"
)
precondition(
    Set(appResourceDestinations).count == appResourceDestinations.count,
    "AppResources.txt entries must have unique destination names"
)

let package = Package(
    name: "NexGenVideo",
    defaultLocalization: "en",
    // macOS 26 is the newest released product floor. Xcode 27 keeps the dormant
    // Music Understanding adapter compiling behind its macOS 27 availability gate.
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "NexGenVideo", targets: ["NexGenVideo"]),
        .executable(name: "NexGenVideoDiagnostics", targets: ["NexGenVideoDiagnostics"]),
        .executable(name: "NexGenVideoAppKitTestHost", targets: ["NexGenVideoAppKitTestHost"]),
        .executable(name: "NexGenVideoBpyService", targets: ["NexGenVideoBpyService"]),
        .executable(name: "NexGenVideoBpySupervisor", targets: ["NexGenVideoBpySupervisor"]),
        .executable(name: "NexGenVideoBpyStorage", targets: ["NexGenVideoBpyStorage"]),
        // The first loadable pack — built as a dynamic library, then assembled +
        // signed into `musicvideo.ngvpack` by the release workflow. NOT a
        // dependency of the app: it ships OUTSIDE the DMG and loads at runtime.
        .library(name: "MusicvideoPlugin", type: .dynamic, targets: ["MusicvideoPlugin"]),
        .library(name: "FixtureFictionPlugin", type: .dynamic, targets: ["FixtureFictionPlugin"]),
    ],
    dependencies: [
        // NexGenEngine is its OWN package (Engine/) so the app AND the pack link its
        // DYNAMIC product — one shared `Pack`/`PackEntry` class, embedded once in
        // Contents/Frameworks. A same-package target dependency would statically absorb
        // the engine into both binaries and break the cross-bundle PackEntry cast.
        .package(path: "Engine"),
        .package(
            url: "https://github.com/modelcontextprotocol/swift-sdk.git",
            .upToNextMinor(from: "0.12.0")
        ),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.7.0"),
        .package(url: "https://github.com/getsentry/sentry-cocoa", from: "8.40.0"),
        .package(url: "https://github.com/huggingface/swift-transformers", from: "1.3.3"),
        .package(url: "https://github.com/airbnb/lottie-ios", from: "4.6.1"),
        // ONNX Runtime (ObjC/C bindings via a checksummed pod-archive binaryTarget) — the on-device
        // inference runtime behind the app's Demucs (stem separation) and Beat This! (neural downbeat)
        // implementations of the engine's audio-ML seams.
        // Temporary mirror of Microsoft's package 1.24.2 (commit b7fb7f7d, Microsoft's binary checksums
        // unchanged) while the official repository and download host are unavailable (#1043). Switch back
        // to https://github.com/microsoft/onnxruntime-swift-package-manager once it works again.
        .package(url: "https://github.com/iret77/onnxruntime-swift-package-manager", exact: "1.24.2-ngv.1"),
    ],
    targets: [
        .executableTarget(
            name: "NexGenVideoAppKitTestHost", dependencies: ["AppKitTestHostSupport"],
            path: "Tests/AppKitTestHost"
        ),
        .target(
            name: "AppKitTestHostSupport", path: "Tests/AppKitTestHostSupport",
            cSettings: [.unsafeFlags(["-fobjc-arc"])],
            linkerSettings: [.linkedFramework("AppKit")]
        ),
        .target(name: "BpyRuntimeProtocol", dependencies: ["BpySupervisorPOSIX"], path: "Sources/BpyRuntimeProtocol"),
        .target(name: "BpySupervisorPOSIX", path: "Sources/BpySupervisorPOSIX",
                linkerSettings: [.linkedFramework("Foundation")]),
        .executableTarget(
            name: "NexGenVideoBpyService", dependencies: ["BpyRuntimeProtocol"],
            path: "Sources/NexGenVideoBpyService", linkerSettings: [.linkedLibrary("proc", .when(platforms: [.macOS]))]
        ),
        .executableTarget(
            name: "NexGenVideoBpySupervisor", dependencies: ["BpyRuntimeProtocol", "BpySupervisorPOSIX"], path: "Sources/NexGenVideoBpySupervisor",
            linkerSettings: [.linkedLibrary("proc", .when(platforms: [.macOS]))]
        ),
        .executableTarget(
            name: "NexGenVideoBpyStorage", dependencies: ["BpyRuntimeProtocol"], path: "Sources/NexGenVideoBpyStorage",
            linkerSettings: [.linkedLibrary("proc", .when(platforms: [.macOS]))]
        ),
        .target(name: "HangStackSampler", path: "Sources/HangStackSampler"),
        .target(name: "HangDiagnostics", path: "Sources/HangDiagnostics"),
        .executableTarget(
            name: "NexGenVideoDiagnostics",
            dependencies: ["HangDiagnostics"],
            path: "Sources/NexGenVideoDiagnostics"
        ),
        .executableTarget(
            name: "NexGenVideo",
            dependencies: [
                "BpyRuntimeProtocol",
                "HangDiagnostics",
                "HangStackSampler",
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "Sentry", package: "sentry-cocoa"),
                .product(name: "Tokenizers", package: "swift-transformers"),
                .product(name: "Lottie", package: "lottie-ios"),
                .product(name: "NexGenEngine", package: "Engine"),
                "whisper",
                .product(name: "onnxruntime", package: "onnxruntime-swift-package-manager"),
            ],
            path: "Sources/NexGenVideo",
            exclude: [
                "Resources/Info.plist",
                "Resources/AppIcon.icns",
                "Resources/AppIcon.png",
                "Resources/AppResources.txt",
                "ThreeD/BpyMediaCancellationAcceptance.swift",
                "ThreeD/BpyMemoryRuntimeAcceptance.swift",
                "ThreeD/BpyReapedRecoveryAcceptance.swift",
                "ThreeD/BpyRoleLockAcceptance.swift",
                "ThreeD/BpySourceBindingAcceptance.swift",
                "ThreeD/BpyStorageRecoveryAcceptance.swift",
            ],
            resources: appResourceEntries.map { .copy("Resources/\($0)") },
            linkerSettings: [
                .linkedLibrary("proc", .when(platforms: [.macOS])),
                .unsafeFlags(
                    ["-Xlinker", "-weak_framework", "-Xlinker", "MusicUnderstanding"],
                    .when(platforms: [.macOS])
                ),
            ]
        ),
        // Vendored whisper.cpp (macOS/arm64 slice) — on-device speech recognition behind the app's
        // AudioTranscribing seam. See Vendor/README.md for provenance + update steps.
        .binaryTarget(name: "whisper", path: "Vendor/whisper.xcframework"),
        // The musicvideo format pack. Links the shared NexGenEngine dynamic product
        // (from the Engine package) so its `Pack`/`PackEntry` metadata is IDENTICAL to
        // the host's. Its knowledge (pattern library, phase docs, badge) ships as target
        // resources, assembled into the `.ngvpack` alongside the signed dylib.
        .target(
            name: "MusicvideoPlugin",
            dependencies: [.product(name: "NexGenEngine", package: "Engine")],
            path: "Sources/MusicvideoPlugin",
            resources: [
                .copy("Resources/MusicvideoPack"),
            ]
        ),
        .target(
            name: "FixtureFictionPlugin",
            dependencies: [.product(name: "NexGenEngine", package: "Engine")],
            path: "Sources/FixtureFictionPlugin",
            resources: [
                .copy("Resources/FixtureFictionPack"),
            ]
        ),
        .target(name: "BpyProcessTestSupport", path: "Tests/BpyProcessTestSupport"),
        .target(
            name: "ProductionKnowledgeColdTestSupport",
            dependencies: [.product(name: "NexGenEngine", package: "Engine")],
            path: "Tests/ProductionKnowledgeColdTestSupport"
        ),
        .testTarget(
            name: "NexGenVideoTests",
            dependencies: [
                "BpyRuntimeProtocol",
                "BpySupervisorPOSIX",
                "BpyProcessTestSupport",
                "ProductionKnowledgeColdTestSupport",
                "HangDiagnostics",
                "NexGenVideo",
                .product(name: "NexGenEngine", package: "Engine"),
                .product(name: "MCP", package: "swift-sdk"),
                "MusicvideoPlugin",
                "FixtureFictionPlugin",
            ],
            path: "Tests/NexGenVideoTests"
        ),
        // Depends on MusicvideoPlugin too: the pack is no longer compiled into the
        // engine, so the pack-specific tests link it and register it explicitly.
        .testTarget(
            name: "NexGenEngineTests",
            dependencies: [
                .product(name: "NexGenEngine", package: "Engine"),
                "MusicvideoPlugin",
                "FixtureFictionPlugin",
                "ProductionKnowledgeColdTestSupport",
            ],
            path: "Tests/NexGenEngineTests",
            resources: [
                .copy("Fixtures"),
                .copy("Goldens"),
            ]
        ),
    ]
)
