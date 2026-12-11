import Testing
@testable import NexGenEngine

@Suite("Music assembly proof")
struct MusicAssemblyProofTests {
    @Test("accepts one exact song and current coverage evidence")
    func acceptsCurrentProof() throws {
        try MusicAssemblyProofValidatorV1.validate(proof())
    }

    @Test("Musicvideo picture coverage rejects opening, internal and trailing gaps", arguments: ["opening", "internal", "trailing"])
    func rejectsIncompleteSongPicture(gap: String) {
        let assembly = assembly(firstStart: gap == "opening" ? 1 : 0,
            secondStart: gap == "internal" ? 61 : 60,
            secondDuration: gap == "opening" ? 60 : 59)
        #expect(throws: MusicvideoProductionValidationErrorV1.coverageMissing("assembly.full_song")) {
            try MusicAssemblyProofValidatorV1.validate(proof(), assembly: assembly)
        }
    }

    @Test("Musicvideo picture covers the exact song without changing generic assembly policy")
    func acceptsCompleteSongPicture() throws {
        try MusicAssemblyProofValidatorV1.validate(proof(), assembly: assembly())
    }

    private func assembly(firstStart: Int = 0, secondStart: Int = 60, secondDuration: Int = 60) -> TimelineAssemblyProofV1 {
        TimelineAssemblyProofV1(project: "demo", phase: "final", timelineFPS: 30,
            videoTrackID: "video", audioTrackID: "audio", generatedAt: "fixture", placements: [
                .init(shotID: "s001", clipID: "clip-1", sourcePath: "s001.mov", sourceSHA256: hash("a"),
                    sourceKind: .video, startFrame: firstStart, durationFrames: 60, motion: nil),
                .init(shotID: "s002", clipID: "clip-2", sourcePath: "s002.mov", sourceSHA256: hash("b"),
                    sourceKind: .video, startFrame: secondStart, durationFrames: secondDuration, motion: nil),
            ])
    }

    @Test("rejects duplicate additional audio assets")
    func rejectsDuplicateAudioAssets() {
        let layer = audioLayer(mediaID: "ambience", clipID: "ambience-1")
        let invalid = MusicAssemblyProofV1(
            projectID: "demo",
            performanceBindingSHA256: hash("b"),
            coveragePlanSHA256: hash("c"),
            timelineAssemblySHA256: hash("d"),
            originalSong: audioLayer(mediaID: "song", clipID: "song-1"),
            providerAudioSuppressed: true,
            additionalAudioLayers: [
                layer,
                audioLayer(mediaID: layer.mediaID, clipID: "ambience-2"),
            ],
            roles: []
        )

        #expect(throws: MusicvideoProductionValidationErrorV1.self) {
            try MusicAssemblyProofValidatorV1.validate(invalid)
        }
    }

    @Test("rejects coverage shorter than its declared continuous minimum")
    func rejectsShortCoverage() {
        let invalid = MusicAssemblyProofV1(
            projectID: "demo",
            performanceBindingSHA256: hash("b"),
            coveragePlanSHA256: hash("c"),
            timelineAssemblySHA256: hash("d"),
            originalSong: audioLayer(mediaID: "song", clipID: "song-1"),
            providerAudioSuppressed: true,
            additionalAudioLayers: [],
            roles: [
                .init(
                    coverageID: "dance-main",
                    roleID: "full-body",
                    assemblyRoleID: "dance-master",
                    shotIDs: ["s001"],
                    clipIDs: ["clip-1"],
                    minimumContinuousSeconds: 4,
                    provedContinuousSeconds: 3.5
                ),
            ]
        )

        #expect(throws: MusicvideoProductionValidationErrorV1.self) {
            try MusicAssemblyProofValidatorV1.validate(invalid)
        }
    }

    private func proof() -> MusicAssemblyProofV1 {
        MusicAssemblyProofV1(
            projectID: "demo",
            performanceBindingSHA256: hash("b"),
            coveragePlanSHA256: hash("c"),
            timelineAssemblySHA256: hash("d"),
            originalSong: audioLayer(mediaID: "song", clipID: "song-1"),
            providerAudioSuppressed: true,
            additionalAudioLayers: [
                audioLayer(mediaID: "ambience", clipID: "ambience-1"),
            ],
            roles: [
                .init(
                    coverageID: "dance-main",
                    roleID: "full-body",
                    assemblyRoleID: "dance-master",
                    shotIDs: ["s001"],
                    clipIDs: ["clip-1"],
                    minimumContinuousSeconds: 4,
                    provedContinuousSeconds: 4
                ),
            ]
        )
    }

    private func audioLayer(mediaID: String, clipID: String) -> MusicAssemblyAudioLayerV1 {
        MusicAssemblyAudioLayerV1(
            mediaID: mediaID,
            clipID: clipID,
            path: "audio/\(mediaID).wav",
            sha256: hash("a"),
            startFrame: 0,
            durationFrames: 120
        )
    }

    private func hash(_ value: String) -> String {
        String(repeating: value, count: 64)
    }
}

extension MusicAssemblyProofTests {
    @Test("the owner's song is never replaced: provider audio stays muted and the song starts at frame zero")
    func ownerSongIsNeverReplaced() throws {
        let base = proof()
        func variant(suppressed: Bool = true, songStart: Int = 0) -> MusicAssemblyProofV1 {
            MusicAssemblyProofV1(projectID: base.projectID, performanceBindingSHA256: base.performanceBindingSHA256,
                coveragePlanSHA256: base.coveragePlanSHA256, timelineAssemblySHA256: base.timelineAssemblySHA256,
                originalSong: MusicAssemblyAudioLayerV1(mediaID: "song", clipID: "song-1", path: "audio/song.wav",
                    sha256: hash("a"), startFrame: songStart, durationFrames: 120),
                providerAudioSuppressed: suppressed, additionalAudioLayers: base.additionalAudioLayers, roles: base.roles)
        }
        try MusicAssemblyProofValidatorV1.validate(variant())
        #expect(throws: MusicvideoProductionValidationErrorV1.invalidField("assembly")) {
            try MusicAssemblyProofValidatorV1.validate(variant(suppressed: false))
        }
        #expect(throws: MusicvideoProductionValidationErrorV1.invalidField("assembly")) {
            try MusicAssemblyProofValidatorV1.validate(variant(songStart: 12))
        }
    }
}
