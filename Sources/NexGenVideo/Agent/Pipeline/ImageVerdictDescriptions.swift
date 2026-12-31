import Foundation
import NexGenEngine

/// How the Bible describes each entity that is a state or a variant, and which images it binds to the entity.
struct ImageVerdictDescriptions {
    /// SHA-256 of the description by Bible entity.
    let digests: [String: String]
    private let bible: Bible?
    private let dataRoot: URL

    init(bible: Bible?, variants: [BibleIdentityVariantV1], states: [BibleEntityStateV1], dataRoot: URL) throws {
        struct Description: Encodable {
            var description: String?
            var condition: String?
            var changedAttributes: [String: String]?
        }
        var descriptions: [String: Description] = [:]
        for state in states {
            descriptions[state.stateID, default: .init()].description = state.description
            descriptions[state.stateID, default: .init()].condition = state.condition
        }
        for variant in variants { descriptions[variant.variantEntityID, default: .init()].changedAttributes = variant.changedAttributes }
        digests = try descriptions.mapValues { FileDigest.sha256(of: try PlanningWriterIO.json($0)) }
        self.bible = bible
        self.dataRoot = dataRoot
    }

    static func saved(dataRoot: URL) throws -> Self {
        let hasBible = FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(PipelineLayout.bibleFile).path)
        return try .init(bible: hasBible ? YAMLArtifactStore(dataRoot: dataRoot).load(Bible.self, at: PipelineLayout.bibleFile) : nil,
            variants: BibleIdentityVariantStoreV1.loadIfPresent(dataRoot: dataRoot)?.variants ?? [],
            states: BibleEntityStateStoreV1.loadIfPresent(dataRoot: dataRoot)?.states ?? [], dataRoot: dataRoot)
    }

    /// The description the image shows; nil while the Bible does not bind the image to this entity.
    func digest(ofImage sha256: String, for subject: ImageVerdictV1.Subject) -> String? {
        guard let digest = digests[subject.entityID], let bible else { return nil }
        let isBound = GeneratedImageGate.uses(bible).contains { use in
            guard use.kind == subject.kind, use.entityID == subject.entityID,
                  let url = try? ProjectLocalFile.resolve(use.path, dataRoot: dataRoot) else { return false }
            return (try? FileDigest.sha256(of: url)) == sha256
        }
        return isBound ? digest : nil
    }
}

extension ImageVerdictDocument {
    /// A look usually comes before the Bible binds its image, so the write that binds it also binds the look to the description.
    static func bindDescriptions(saved: ImageVerdictDescriptions?, written: ImageVerdictDescriptions, dataRoot: URL) throws {
        guard FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(path).path) else { return }
        var document = try load(dataRoot: dataRoot)
        for index in document.verdicts.indices where document.verdicts[index].descriptionSHA256 == nil {
            let verdict = document.verdicts[index]
            document.verdicts[index].descriptionSHA256 = saved?.digest(ofImage: verdict.sha256, for: verdict.subject)
                ?? written.digest(ofImage: verdict.sha256, for: verdict.subject)
        }
        try document.save(dataRoot: dataRoot)
    }
}
