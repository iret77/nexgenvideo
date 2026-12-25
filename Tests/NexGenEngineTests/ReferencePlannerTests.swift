import Foundation
import Testing
@testable import MusicvideoPlugin
@testable import NexGenEngine

/// The planner filters by on-disk file
/// existence, so the fixture tests create real (empty) files in a temp project dir.
@Suite("Reference planner")
struct ReferencePlannerTests {
    @Test("view scoring priority matches the reference")
    func scoring() {
        #expect(ReferencePlanner.scoreView("front", requested: "front") == 1.0)   // exact requested match wins
        #expect(ReferencePlanner.scoreView("floorplan", requested: nil) == 0.95)
        #expect(ReferencePlanner.scoreView("front", requested: nil) == 0.7)
        #expect(ReferencePlanner.scoreView("wide", requested: nil) == 0.65)
        #expect(ReferencePlanner.scoreView("lighting_anchor", requested: nil) == 0.55)
        #expect(ReferencePlanner.scoreView("side", requested: nil) == 0.4)
        #expect(ReferencePlanner.scoreView("back", requested: nil) == 0.4)
        #expect(ReferencePlanner.scoreView("expression_smile", requested: nil) == 0.35)
        #expect(ReferencePlanner.scoreView("", requested: nil) == 0.45)
        #expect(ReferencePlanner.scoreView("threequarter", requested: nil) == 0.5)
    }

    @Test("image-model reference caps")
    func caps() {
        #expect(ImageModelCaps.maxReferenceImages(.googleGemini3Pro) == 6)
        #expect(ImageModelCaps.maxReferenceImages(.openaiGptImage2) == 10)
        #expect(ImageModelCaps.maxReferenceImages(.runwayGen4Image) == 3)
        #expect(ImageModelCaps.maxReferenceImages(.falGptImage1) == 4)
        #expect(ImageModelCaps.maxReferenceImages(.falGptImage25FlareEdit) == 16)
        #expect(ImageModelCaps.maxReferenceImages(.falGptImage25SunburstEdit) == 16)
        #expect(ImageModelCaps.maxReferenceImages(.falGptImage25Flare) == nil)
        #expect(ImageModelCaps.maxReferenceImages(.googleImagen4Ultra) == nil)   // supports_refs == false → fallback
        #expect(ImageModelCaps.maxReferenceImages(.other) == nil)
    }

    /// A temp project dir populated with the given (empty) relative files.
    static func fixtureDir(_ relPaths: [String]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("refplan-" + UUID().uuidString)
        for rel in relPaths {
            let url = dir.appendingPathComponent(rel)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        return dir
    }

    @Test("planner keeps the highest-priority ref and drops the rest past the cap")
    func dropsOverCap() throws {
        // Valid Character sheet keys are front/side/back/expression_*. front (0.7) is
        // the unique top; with a cap of 1 the three lower-scored sheets are dropped.
        let sheets = ["front": "b/front.png", "side": "b/side.png",
                      "back": "b/back.png", "expression_smile": "b/smile.png"]
        let dir = try Self.fixtureDir(Array(sheets.values))
        defer { try? FileManager.default.removeItem(at: dir) }
        let char = try Character(id: "hero", name: "Hero", visualPrompt: "p", sheets: sheets)
        let bible = try Bible(project: "p", generated: "t", generator: "g", characters: [char])
        let plan = ReferencePlanner.planShotRefs(
            projectDir: dir, bible: bible, characterRefs: ["hero"], locationRef: nil, propRefs: [],
            characterViews: [:], locationView: nil, propViews: [:], maxRefs: 1)
        #expect(plan.refs.map(\.view) == ["front"])
        #expect(Set(plan.dropped.map(\.view)) == ["side", "back", "expression_smile"])
    }

    @Test("refs whose files don't exist are filtered out")
    func missingFilesFiltered() throws {
        let dir = try Self.fixtureDir(["b/front.png"])   // side.png intentionally absent
        defer { try? FileManager.default.removeItem(at: dir) }
        let char = try Character(id: "hero", name: "Hero", visualPrompt: "p",
                                 sheets: ["front": "b/front.png", "side": "b/side.png"])
        let bible = try Bible(project: "p", generated: "t", generator: "g", characters: [char])
        let plan = ReferencePlanner.planShotRefs(
            projectDir: dir, bible: bible, characterRefs: ["hero"], locationRef: nil, propRefs: [],
            characterViews: [:], locationView: nil, propViews: [:], maxRefs: 9)
        #expect(plan.refs.map(\.view) == ["front"])
        #expect(plan.dropped.isEmpty)
    }

    @Test("required semantic jobs are never discarded to fit the offering cap")
    func explicitReferencesArePlanned() throws {
        let dir = try Self.fixtureDir([
            "explicit/board.png",
            "b/front.png",
        ])
        defer { try? FileManager.default.removeItem(at: dir) }
        let character = try Character(
            id: "hero",
            name: "Hero",
            visualPrompt: "p",
            sheets: ["front": "b/front.png"]
        )
        let bible = try Bible(
            project: "p",
            generated: "t",
            generator: "g",
            characters: [character]
        )
        let plan = ReferencePlanner.planShotRefs(
            projectDir: dir,
            bible: bible,
            characterRefs: ["hero"],
            locationRef: nil,
            propRefs: [],
            characterViews: [:],
            locationView: nil,
            propViews: [:],
            referenceImageRefs: ["explicit/board.png"],
            maxRefs: 1
        )

        #expect(plan.refs.map(\.path) == ["explicit/board.png", "b/front.png"])
        #expect(plan.dropped.isEmpty)
        #expect(plan.deficits.contains {
            $0.requirementID == "offering:image-reference-capacity"
        })
    }

    @Test("multiple identities location prop and lighting all remain required")
    func semanticCoverageIsRequired() throws {
        let files = [
            "characters/ari.png", "characters/bea.png", "locations/studio.png",
            "props/mic.png", "look/light.png",
        ]
        let dir = try Self.fixtureDir(files)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ari = try Character(
            id: "ari", name: "Ari", visualPrompt: "p",
            sheets: ["front": "characters/ari.png"]
        )
        let bea = try Character(
            id: "bea", name: "Bea", visualPrompt: "p",
            sheets: ["front": "characters/bea.png"]
        )
        let location = try Location(
            id: "studio", name: "Studio", visualPrompt: "p",
            sheets: ["wide": "locations/studio.png"]
        )
        let prop = try Prop(
            id: "mic", name: "Mic", visualPrompt: "p",
            sheets: ["front": "props/mic.png"]
        )
        let bible = try Bible(
            project: "p", generated: "t", generator: "g",
            look: LookGuide(style: "film", lightingAnchor: "look/light.png"),
            characters: [ari, bea], props: [prop], locations: [location]
        )
        let plan = ReferencePlanner.planShotRefs(
            projectDir: dir,
            bible: bible,
            characterRefs: ["ari", "bea"],
            locationRef: "studio",
            propRefs: ["mic"],
            characterViews: [:],
            locationView: nil,
            propViews: [:],
            maxRefs: 4
        )

        #expect(plan.refs.count == 5)
        #expect(plan.refs.allSatisfy { $0.isRequired })
        #expect(Set(plan.refs.flatMap(\.requirementIDs)) == Set([
            "character:ari", "character:bea", "location:studio", "prop:mic",
            "lighting:look",
        ]))
        #expect(plan.deficits.contains {
            $0.requirementID == "offering:image-reference-capacity"
        })
    }

    @Test("a selected outfit variant consumes its derived Canon")
    func outfitVariantUsesDerivedCanon() throws {
        let dir = try Self.fixtureDir([
            "characters/mouse.png",
            "characters/mouse-red.png",
        ])
        defer { try? FileManager.default.removeItem(at: dir) }
        try YAMLArtifactStore(dataRoot: dir).save(
            ProjectMeta(project: "p", mode: .section),
            to: PipelineLayout.projectFile
        )
        let base = try Character(
            id: "mouse",
            name: "Mouse",
            visualPrompt: "A grey mouse in a purple waistcoat.",
            attributes: [
                "species": "grey mouse",
                "wardrobe": "purple waistcoat",
            ],
            sheets: ["front": "characters/mouse.png"]
        )
        let variant = try Character(
            id: "mouse_red",
            name: "Mouse — red outfit",
            visualPrompt: "The same grey mouse in a red waistcoat.",
            attributes: [
                "species": "grey mouse",
                "wardrobe": "red waistcoat",
            ],
            sheets: ["front": "characters/mouse-red.png"]
        )
        let bible = try Bible(
            project: "p",
            generated: "t",
            generator: "g",
            characters: [base, variant]
        )
        try BibleIdentityVariantStoreV1.validate(
            BibleIdentityVariantsV1(
                project: "p",
                revision: 1,
                variants: [
                    BibleIdentityVariantV1(
                        baseEntityID: "mouse",
                        variantEntityID: "mouse_red",
                        changedAttributes: ["wardrobe": "red waistcoat"],
                        inheritedIdentityPaths: ["characters/mouse.png"]
                    ),
                ]
            ),
            bible: bible,
            dataRoot: dir
        )
        let plan = ReferencePlanner.planShotRefs(
            projectDir: dir,
            bible: bible,
            characterRefs: ["mouse_red"],
            locationRef: nil,
            propRefs: [],
            characterViews: ["mouse_red": "front"],
            locationView: nil,
            propViews: [:],
            maxRefs: 1,
            includeLightingAnchor: false
        )

        #expect(plan.deficits.isEmpty)
        #expect(plan.refs.map(\.path) == ["characters/mouse-red.png"])
        #expect(plan.refs.first?.entityId == "mouse_red")
    }
}
