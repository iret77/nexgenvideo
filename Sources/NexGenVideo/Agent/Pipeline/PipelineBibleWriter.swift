import Foundation
import NexGenEngine

enum PipelineBibleWriter {
    /// `states` replaces the saved states; omitted, the saved ones must still fit the Bible.
    static func write(_ bible: Bible, variants: BibleIdentityVariantsV1, states: BibleEntityStatesV1? = nil, dataRoot: URL) throws {
        try bible.validate()
        for path in referencePaths(bible) {
            try PipelineProductionAssetEvidence.requireStagedImage(path, dataRoot: dataRoot)
        }
        try PipelineProductionAssetEvidence.requireBible(bible, dataRoot: dataRoot, validateVariants: false, comparesDescriptions: false)
        try BibleIdentityVariantStoreV1.validate(variants, bible: bible, dataRoot: dataRoot)
        let kept = try states ?? BibleEntityStateStoreV1.loadIfPresent(dataRoot: dataRoot)
        if let kept { try BibleEntityStateStoreV1.validate(kept, bible: bible, variants: variants.variants) }
        let described = try? ImageVerdictDescriptions.saved(dataRoot: dataRoot)
        let current = [PipelineLayout.bibleFile, PipelineLayout.bibleIdentityVariantsFile, PipelineLayout.bibleEntityStatesFile]
        let archives = try current.compactMap { path -> (path: String, bytes: Data)? in
            guard FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(path).path) else { return nil }
            let original = try ProjectLocalFile.resolve(path, dataRoot: dataRoot)
            let parent = (path as NSString).deletingLastPathComponent
            let archive = parent + "/history/" + original.deletingPathExtension().lastPathComponent
                + "-" + UUID().uuidString.lowercased() + "." + original.pathExtension
            return (archive, try Data(contentsOf: original))
        }
        let lineage = BibleReferenceLineageV1.isEnabled(dataRoot: dataRoot) ? [] : [BibleReferenceLineageV1.path]
        try ArtifactTransaction.perform(paths: (current + archives.map(\.path) + lineage + [ImageVerdictDocument.path]).map { dataRoot.appendingPathComponent($0) }, dataRoot: dataRoot) {
            for archive in archives {
                _ = try ProjectLocalFile.ensureDirectory((archive.path as NSString).deletingLastPathComponent, dataRoot: dataRoot)
                try archive.bytes.write(to: dataRoot.appendingPathComponent(archive.path), options: .atomic)
            }
            try YAMLArtifactStore(dataRoot: dataRoot).save(bible, to: PipelineLayout.bibleFile)
            for path in lineage { try BibleReferenceLineageV1.bytes.write(to: dataRoot.appendingPathComponent(path), options: .atomic) }
            try BibleIdentityVariantStoreV1.save(variants, bible: bible, dataRoot: dataRoot)
            if let states { try BibleEntityStateStoreV1.save(states, bible: bible, variants: variants.variants, dataRoot: dataRoot) }
            try ImageVerdictDocument.bindDescriptions(saved: described, written: ImageVerdictDescriptions(bible: bible,
                variants: variants.variants, states: kept?.states ?? [], dataRoot: dataRoot), dataRoot: dataRoot)
            try PipelineProductionAssetEvidence.requireBible(bible, dataRoot: dataRoot, comparesDescriptions: false)
        }
    }

    static func referencePaths(_ bible: Bible) -> [String] {
        let characterPaths: [String] = bible.characters.flatMap { entity -> [String] in
            entity.referenceImages + Array(entity.sheets.values)
        }
        let ensemblePaths: [String] = bible.ensembles.flatMap { entity -> [String] in
            entity.referenceImages + Array(entity.sheets.values)
        }
        let propPaths: [String] = bible.props.flatMap { entity -> [String] in
            entity.referenceImages + Array(entity.sheets.values)
        }
        var paths: [String] = characterPaths
        paths.append(contentsOf: ensemblePaths)
        paths.append(contentsOf: propPaths)
        for entity in bible.locations {
            paths += entity.referenceImages + Array(entity.sheets.values) + entity.zones.flatMap(\.bibleAssets)
            if !entity.floorplan.isEmpty { paths.append(entity.floorplan) }
            if !entity.scene3d.panorama.isEmpty { paths.append(entity.scene3d.panorama) }
        }
        if !bible.look.lightingAnchor.isEmpty { paths.append(bible.look.lightingAnchor) }
        return Array(Set(paths)).sorted()
    }
}
