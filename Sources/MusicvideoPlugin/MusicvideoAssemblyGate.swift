import Foundation
import NexGenEngine

enum MusicvideoAssemblyGate {
    static func requireCurrent(
        assembly: TimelineAssemblyProofV1,
        dataRoot: URL
    ) throws {
        guard appliesToCurrentProject(dataRoot: dataRoot) else {
            return
        }
        do {
            let performanceData = try read(
                MusicPerformanceBindingV1.relativePath,
                dataRoot: dataRoot
            )
            let coverageData = try read(
                MusicPerformanceCoverageV1.relativePath,
                dataRoot: dataRoot
            )
            let assemblyData = try read("assembly.json", dataRoot: dataRoot)
            let proofData = try read(MusicAssemblyProofV1.relativePath, dataRoot: dataRoot)
            let performance = try JSONDecoder().decode(
                MusicPerformanceBindingV1.self,
                from: performanceData
            )
            let coverage = try JSONDecoder().decode(
                MusicPerformanceCoverageV1.self,
                from: coverageData
            )
            let proof = try JSONDecoder().decode(MusicAssemblyProofV1.self, from: proofData)
            try MusicAssemblyProofValidatorV1.validate(proof, assembly: assembly)
            guard proof.projectID == assembly.project,
                  performance.projectID == assembly.project,
                  coverage.projectID == assembly.project,
                  proof.performanceBindingSHA256 == FileDigest.sha256(of: performanceData),
                  proof.coveragePlanSHA256 == FileDigest.sha256(of: coverageData),
                  proof.timelineAssemblySHA256 == FileDigest.sha256(of: assemblyData),
                  proof.originalSong.path == performance.trackPath,
                  proof.originalSong.sha256 == performance.trackSHA256,
                  proof.originalSong.startFrame
                    == Int((performance.finalMix.originalSongTimelineStartSeconds
                        * Double(assembly.timelineFPS)).rounded()),
                  proof.providerAudioSuppressed == performance.finalMix.providerSongAudioMuted,
                  assembly.audioTrackID != nil else {
                throw MusicvideoProductionValidationErrorV1.sourceMismatch("assembly")
            }
            _ = try ProjectLocalFile.requireHash(
                proof.originalSong.sha256,
                at: proof.originalSong.path,
                dataRoot: dataRoot
            )
            let additionalIDs = Set(proof.additionalAudioLayers.map(\.mediaID))
            guard additionalIDs.isSubset(
                of: Set(performance.finalMix.approvedAdditionalLayerIDs)
            ) else {
                throw MusicvideoProductionValidationErrorV1.sourceMismatch(
                    "assembly.audio_layers"
                )
            }
            for layer in proof.additionalAudioLayers {
                _ = try ProjectLocalFile.requireHash(
                    layer.sha256,
                    at: layer.path,
                    dataRoot: dataRoot
                )
            }

            let proofByKey = Dictionary(uniqueKeysWithValues: proof.roles.map {
                ($0.coverageID + ":" + $0.roleID, $0)
            })
            var expectedKeys = Set<String>()
            let placementsByShot = Dictionary(uniqueKeysWithValues:
                assembly.placements.map { ($0.shotID, $0) }
            )
            for item in coverage.items {
                let exceptions = Set(item.approvedExceptionRoleIDs)
                for roleID in item.requiredRoleIDs where !exceptions.contains(roleID) {
                    let key = item.id + ":" + roleID
                    expectedKeys.insert(key)
                    guard let evidence = item.evidence.first(where: {
                        $0.roleID == roleID
                    }),
                          let role = proofByKey[key],
                          role.assemblyRoleID == evidence.assemblyRoleID,
                          role.minimumContinuousSeconds
                            == evidence.minimumContinuousSeconds,
                          Set(role.shotIDs).isSubset(of: Set(evidence.shotIDs)),
                          !role.shotIDs.isEmpty else {
                        throw MusicvideoProductionValidationErrorV1.coverageMissing(key)
                    }
                    var longest = 0.0
                    for (shotID, clipID) in zip(role.shotIDs, role.clipIDs) {
                        guard let placement = placementsByShot[shotID],
                              placement.clipID == clipID else {
                            throw MusicvideoProductionValidationErrorV1.sourceMismatch(key)
                        }
                        let duration = Double(placement.durationFrames)
                            / Double(assembly.timelineFPS)
                        guard duration + 0.000_001 >= evidence.minimumContinuousSeconds else {
                            throw MusicvideoProductionValidationErrorV1.coverageMissing(key)
                        }
                        longest = max(longest, duration)
                    }
                    guard abs(longest - role.provedContinuousSeconds) < 0.000_001 else {
                        throw MusicvideoProductionValidationErrorV1.sourceMismatch(key)
                    }
                }
            }
            guard Set(proofByKey.keys) == expectedKeys else {
                throw MusicvideoProductionValidationErrorV1.sourceMismatch("assembly.roles")
            }
        } catch MusicvideoProductionValidationErrorV1.coverageMissing("assembly.full_song") {
            throw GateBlocked("Can't approve \"render\": rebuild the Musicvideo assembly to cover the complete song from frame 0 without gaps.")
        } catch let blocked as GateBlocked {
            throw blocked
        } catch {
            throw GateBlocked(
                "Can't approve \"render\": the Music Video assembly proof is missing, stale, "
                    + "or incomplete (\(error))."
            )
        }
    }

    private static func read(_ path: String, dataRoot: URL) throws -> Data {
        try Data(contentsOf: ProjectLocalFile.resolve(path, dataRoot: dataRoot))
    }

    private static func appliesToCurrentProject(dataRoot: URL) -> Bool {
        let url = FrameInventory.projectHome(of: dataRoot).appendingPathComponent("ngv.json")
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["activePlugin"] as? String == "musicvideo",
              let rawVersion = object["activePluginVersion"] as? String,
              let version = semanticVersion(rawVersion) else {
            return false
        }
        return version.0 > 0
            || version.1 > 5
            || (version.1 == 5 && version.2 >= 8)
    }

    private static func semanticVersion(_ value: String) -> (Int, Int, Int)? {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let major = Int(parts[0]),
              let minor = Int(parts[1]),
              let patch = Int(parts[2]) else { return nil }
        return (major, minor, patch)
    }
}
