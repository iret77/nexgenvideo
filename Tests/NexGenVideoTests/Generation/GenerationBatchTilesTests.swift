import AppKit
import Foundation
import NexGenEngine
import SwiftUI
import Testing
@testable import NexGenVideo

@Suite("Generation batch tiles", .serialized)
@MainActor
struct GenerationBatchTilesTests {
    private enum Outcome { case queued, running, complete, failed, resumable, unconfirmed }

    private struct Stored {
        let editor: EditorViewModel
        let home: URL
        let package: GenerationPackageV1
    }

    private func project() async throws -> Stored {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ngv-tiles-\(UUID().uuidString).ngv")
        try Fixtures.prepareProjectPackage(at: root)
        let editor = EditorViewModel()
        editor.projectURL = root
        let (_, package) = try await GenerationPackageFixture.prepare(editor: editor)
        return Stored(editor: editor, home: try #require(editor.workingRoot), package: package)
    }

    private func cleanup(_ stored: Stored) {
        if let key = ProjectIdentity.existingKey(for: stored.home) { ProjectWorkingCopy.discard(key: key) }
        if let root = stored.editor.projectURL { try? FileManager.default.removeItem(at: root) }
    }

    private func package(_ base: GenerationPackageV1, modality: String = "image", outputs: Int = 1, shot: String = "none", role: String? = nil) throws -> GenerationPackageV1 {
        var fields = try #require(JSONSerialization.jsonObject(with: GenerationPackageV1.canonicalData(base.payload)) as? [String: Any])
        fields["modality"] = modality
        fields["outputCount"] = outputs
        var binding = try #require(fields["binding"] as? [String: Any])
        binding["shotId"] = shot
        if let role { binding["frameRole"] = role }
        fields["binding"] = binding
        return try GenerationPackageV1(payload: JSONDecoder().decode(GenerationPackageV1.Payload.self, from: JSONSerialization.data(withJSONObject: fields)))
    }

    private func item(_ package: GenerationPackageV1, purpose: String = "A full description of the picture", subject: String? = nil, view: String = "front",
                      kind: GenerationSheetSubject.Kind = .prop, title: String? = nil) -> GenerationBatch.Item {
        .init(id: UUID().uuidString, purpose: purpose, package: package,
            sheetSubject: subject.map { .init(kind: kind, name: $0, view: view) }, title: title)
    }

    private func snapshot(_ items: [(GenerationBatch.Item, Outcome)], phase: String? = nil, cancelsRest: Bool = false,
                          authority: Bool = true) throws -> GenerationBatchStore.Snapshot {
        let batch = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: items[0].0.package.payload.binding.projectKey,
            phase: phase, items: items.map(\.0)))
        let unpriced = items.contains { $0.0.package.payload.estimate == nil }
        var journal = try GenerationBatchJournal(approving: batch, authorityID: "fixture", approval: unpriced ? .acceptUnknownPrices : .verifiedPrices)
        for (item, outcome) in items where outcome != .queued {
            let transaction = "transaction-" + item.id
            let entries = placeholders(item, transaction: transaction)
            try journal.beginSubmission(itemID: item.id, packageID: item.package.id, transactionID: transaction, placeholders: entries, batch: batch)
            if outcome == .failed {
                try journal.stop(itemID: item.id, state: .failed, detail: "The provider refused this request.")
                continue
            }
            try journal.recordProviderRequest(itemID: item.id, transactionID: transaction, requestID: "job-" + item.id, resumable: outcome == .resumable)
            if outcome == .complete { try journal.finish(itemID: item.id, outputAssetIDs: entries.map(\.id), batch: batch) }
            if outcome == .resumable || outcome == .unconfirmed { try journal.stop(itemID: item.id, state: .blocked, detail: "The status could not be read.") }
        }
        if cancelsRest { journal.cancelRemaining() }
        return .init(batch: batch, journal: journal, authorityAvailable: authority)
    }

    private func placeholders(_ item: GenerationBatch.Item, transaction: String) -> [MediaManifestEntry] {
        var input = item.package.payload.generationInput
        input.spendTransactionId = transaction
        input.generationPackageID = item.package.id
        let root = URL(fileURLWithPath: "/fixture.ngv"), type = ClipType(rawValue: item.package.payload.modality) ?? .image
        return (0..<item.package.payload.outputCount).map { index in
            MediaAsset(id: "\(item.id)-\(index)", url: root.appendingPathComponent("\(Project.mediaDirectoryName)/\(item.id)-\(index).png"),
                type: type, name: "Output", duration: 1, generationInput: input).toManifestEntry(projectURL: root)
        }
    }

    private func presentation(_ snapshot: GenerationBatchStore.Snapshot, facts: GenerationBatchFacts? = nil, library: Set<String>? = nil,
                              downloads: [String: GenerationBatchPresentation.Download] = [:]) -> GenerationBatchPresentation {
        .init(snapshot: snapshot, facts: facts, progresses: true,
            library: library ?? Set(snapshot.journal.executions.flatMap(\.outputAssetIDs)), downloads: downloads, modelName: { "Model " + $0 })
    }

    // MARK: Names, header and problem line

    @Test(arguments: [1, 11, 50])
    func everyRequestIsOneTileInOrderAndTheHeaderCountsImages(count: Int) async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let items = (0..<count).map { item(stored.package, title: "Look \($0 + 1)") }
        let batch = try snapshot(items.enumerated().map { ($0.element, $0.offset == 0 ? Outcome.complete : .queued) }, phase: "bible")
        let value = presentation(batch)
        #expect(value.tiles.map(\.name) == (1...count).map { "Look \($0)" })
        #expect(value.tiles.map(\.id) == items.map(\.id))
        #expect(value.progress == (count == 1 ? "1 of 1 image" : "1 of \(count) images"))
        #expect(GenerationBatchPresentation.title(of: batch) == "References · " + (count == 1 ? "1 image" : "\(count) images"))
        #expect(value.route == "Model fixture-image · fal.ai")
        #expect(value.problem == nil && value.waiting == nil)
    }

    @Test func aNameComesFromTheSubjectTheShotTheTitleOrThePositionNeverFromTheDescription() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let shot = item(try package(stored.package, shot: "shot-c"), title: "Ignored for a shot")
        let moment = item(try package(stored.package, shot: "shot-d"))
        let long = "The weathered lighthouse keeper of the northern coast"
        let items = [item(stored.package, subject: "Red lantern", view: "front"), item(stored.package, subject: "Red lantern", view: "side"),
            item(stored.package, subject: long), shot, moment, item(stored.package, title: "Night palette"), item(stored.package),
            item(try package(stored.package, modality: "video")), item(try package(stored.package, modality: "audio"))]
        var facts = GenerationBatchFacts()
        facts.places = [shot.id: .init(shot: 3), moment.id: .init(shot: 4, moment: 2)]
        let batch = try snapshot(items.map { ($0, .queued) })
        let value = presentation(batch, facts: facts)
        #expect(value.tiles.map(\.name) == ["Red lantern · front", "Red lantern · side", long, "Shot 3", "Shot 4 · 2", "Night palette",
            "Image 7", "Video 8", "Audio 9"])
        #expect(value.tiles.allSatisfy { $0.help.contains("A full description of the picture") && $0.help.contains("Queued")
            && $0.accessibilityLabel.contains("Model fixture-image · fal.ai") })
        #expect(value.tiles[4].help.contains("Shot 4, moment 2"))
        // Mixed kinds and a batch without a phase.
        #expect(value.progress == "0 of 9 requests")
        #expect(GenerationBatchPresentation.title(of: batch) == "9 requests")
    }

    @Test func theHeaderLeavesCanceledRequestsOutAndNamesRouteAndUnknownPricesOnce() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let unpriced = try stored.package.replacingPricing(estimate: nil, failure: .init(reason: .unsupportedCombination,
            provider: stored.package.payload.target.provider, endpoint: stored.package.payload.target.endpoint, detail: "No estimate"))
        let (_, other) = try await GenerationPackageFixture.prepare(editor: stored.editor, model: "fixture-second")
        let canceled = presentation(try snapshot([(item(stored.package), .complete), (item(stored.package), .running), (item(stored.package), .queued)], cancelsRest: true))
        #expect(canceled.progress == "1 of 2 images")
        #expect(canceled.tiles.map(\.picture) == [.output, .working, .canceled])
        #expect(presentation(try snapshot([(item(unpriced), .queued), (item(unpriced), .queued)])).route == "Model fixture-image · fal.ai · price unknown")
        let mixed = presentation(try snapshot([(item(unpriced), .queued), (item(other), .queued), (item(stored.package), .queued)]))
        #expect(mixed.route == "2 models · 1 price unknown")
        #expect(mixed.routesDiffer)
        #expect(presentation(try snapshot([(item(try package(stored.package, outputs: 4)), .complete)])).progress == "1 of 1 request")
    }

    @Test func routesWithTheSameNameStillCountAsDifferent() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let (_, other) = try await GenerationPackageFixture.prepare(editor: stored.editor, model: "fixture-second")
        let value = try snapshot([(item(stored.package), .queued), (item(other), .queued)])
        let shown = GenerationBatchPresentation(snapshot: value, facts: nil, progresses: true, library: [], modelName: { _ in "Fixture image" })
        #expect(shown.routesDiffer)
        #expect(shown.route.hasPrefix("2 models"))
        #expect(shown.tiles.map(\.route) == [stored.package, other].map { "Fixture image · fal.ai · " + $0.payload.target.endpoint })
    }

    @Test func routesNameOnlyWhatTellsThemApart() {
        func target(_ model: String, _ transport: ProviderTransport, endpoint: String = "shared") -> ResolvedGenerationTarget {
            .init(modelId: model, provider: .higgsfield, endpoint: endpoint,
                binding: .init(provider: .higgsfield, transport: transport, kind: .generation, providerRef: endpoint, billing: .perCall, modelParam: "param"))
        }
        func labels(_ targets: [ResolvedGenerationTarget]) -> [String?] {
            let labels = GenerationBatchReviewProjection.routeLabels(targets) { _ in "Fixture" }
            return targets.map { labels[GenerationBatchReviewProjection.routeID($0)] }
        }
        #expect(labels([target("one", .api)]) == ["Fixture"])
        #expect(labels([target("one", .api), target("one", .mcp)]) == ["Fixture · shared · param · API", "Fixture · shared · param · MCP"])
        #expect(labels([target("one", .api), target("two", .api), target("one", .api, endpoint: "other")])
            == ["Fixture · shared · param · API · one", "Fixture · shared · param · API · two", "Fixture · other · param"])
    }

    @Test func theDockListsTheFirstRequestsInSectionOrder() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let items = [item(stored.package, purpose: "Prop Lantern"), item(stored.package, purpose: "Character Singer"), item(stored.package, purpose: "Character Drummer")]
        let batch = try snapshot(items.map { ($0, .queued) }).batch
        let projection = GenerationBatchReviewProjection(batch: batch, modelName: { _ in "Fixture image" })
        func shown(_ limit: Int) -> [Int] { projection.leading(limit).flatMap(\.items).map(\.manifestIndex) }
        #expect((1...3).map(shown) == [[1], [1, 2], [1, 2, 0]])
        #expect(GenerationBatchFittingRows<EmptyView>.candidates(count: 3) == [3, 2, 1])
    }

    @Test func severalOutputsAreCountedAndAMissingOneIsNotAnImage() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let several = item(try package(stored.package, outputs: 3), title: "Palette"), gone = item(stored.package, title: "Gone")
        let value = try snapshot([(several, .complete), (gone, .complete)])
        let shown = presentation(value, library: ["\(several.id)-1", "\(several.id)-2"])
        #expect(shown.tiles[0].outputs == ["\(several.id)-1", "\(several.id)-2"])
        #expect(shown.tiles[0].caption == "2 × Palette")
        #expect((0..<2).map { shown.tiles[0].outputName($0) } == ["Palette · 1", "Palette · 2"])
        #expect(presentation(value).tiles[1].outputName(0) == "Gone")
        #expect(shown.tiles[1].picture == .notInLibrary)
        #expect(shown.tiles[1].help.hasPrefix("Not in the library"))
        #expect(shown.progress == "2 of 2 requests")
    }

    @Test func aLostResultIsNeutralUntilAShotLacksIt() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let lantern = item(stored.package, subject: "Red lantern"), door = item(stored.package, subject: "Blue door")
        let sky = item(stored.package, title: "Sky"), waiting = item(stored.package, title: "Later")
        let one = try snapshot([(lantern, .failed), (waiting, .resumable)])
        #expect(presentation(one).problem == .init(text: "Red lantern was not generated.", required: false))
        #expect(presentation(one).tiles.map(\.picture) == [.problem(required: false), .paused])
        #expect(presentation(one).waiting == "1 request is waiting for its result.")
        var facts = GenerationBatchFacts()
        facts.missing = [lantern.id: [3]]
        #expect(presentation(one, facts: facts).problem == .init(text: "Red lantern is missing in Shot 3.", required: true))
        #expect(presentation(one, facts: facts).tiles[0].picture == .problem(required: true))
        let all = try snapshot([(lantern, .failed), (door, .failed), (sky, .failed)])
        #expect(presentation(all).problem == .init(text: "3 images were not generated.", required: false))
        facts.missing = [lantern.id: [5, 3], door.id: [8]]
        #expect(presentation(all, facts: facts).problem?.text == "Red lantern and Blue door are missing in Shots 3, 5 and 8.")
    }

    @Test func aFailedDownloadAsksForTheDownloadAndNeverForANewRequest() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let lantern = item(stored.package, subject: "Red lantern"), door = item(stored.package, subject: "Blue door")
        for outcome in [Outcome.unconfirmed, .resumable] {
            let value = try snapshot([(lantern, outcome), (door, .failed)]), output = "\(lantern.id)-0"
            let single = try snapshot([(lantern, outcome)])
            let failed = presentation(single, downloads: [output: .failed])
            #expect(failed.problem == .init(text: "Red lantern was not downloaded.", required: false, retriesDownload: true))
            #expect(failed.problem?.fix == "Retry the download.")
            #expect(failed.tiles[0].picture == .problem(required: false) && failed.tiles[0].stateLabel == "Download failed")
            #expect(failed.failedDownloads == [output] && failed.waiting == nil)
            var facts = GenerationBatchFacts()
            facts.missing = [lantern.id: [3]]
            let needed = presentation(value, facts: facts, downloads: [output: .failed])
            #expect(needed.problem == .init(text: "Red lantern is missing in Shot 3.", required: true, retriesDownload: true))
            let running = presentation(value, facts: facts, downloads: [output: .running])
            #expect(running.tiles[0].picture == .working && running.tiles[0].stateLabel == "Downloading")
            #expect(running.problem == .init(text: "Blue door was not generated.", required: false))
            #expect(running.failedDownloads.isEmpty)
        }
    }

    @Test func aFailedDownloadOffersItsRetryInTheBatch() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let lantern = item(stored.package, subject: "Red lantern")
        let value = try snapshot([(lantern, .resumable)])
        for entry in value.journal.executions[0].placeholders {
            let asset = MediaAsset(entry: entry, resolvedURL: stored.home.appendingPathComponent("missing.png"))
            asset.pendingDownloadURL = URL(string: "https://output.invalid/result.png")
            asset.generationStatus = .failed("The connection was lost.")
            stored.editor.mediaAssets.append(asset)
        }
        stored.editor.generationBatchCoordinator.record(value)
        #expect(GenerationBatchFacts.Request(value, editor: stored.editor)?.undelivered == [lantern.id])
        let window = show(stored, batch: value.batch.id, size: .init(width: 460, height: 300))
        defer { window.close() }
        try await settle(window) { !probes("generation-batch.retry-download." + value.batch.id, in: window).isEmpty }
        #expect(probes("generation-batch.resume." + value.batch.id, in: window).isEmpty)
        #expect(probes("generation-batch.waiting." + value.batch.id, in: window).isEmpty)
    }

    @Test func allBatchesShareOneReadOfTheProjectUntilItChanges() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let coordinator = stored.editor.generationBatchCoordinator
        let lantern = item(stored.package, subject: "Red lantern")
        let values = try [snapshot([(lantern, .complete)]), snapshot([(item(stored.package), .failed)]), snapshot([(item(stored.package), .queued)])]
        for value in values { coordinator.record(value) }
        func covered() throws -> [Set<String>] {
            try values.map { try #require(GenerationBatchFacts.Request($0, editor: stored.editor)).covered }
        }
        let key = GenerationBatchFacts.subjectKey(.init(kind: .prop, name: "Red lantern", view: "front"))
        let before = coordinator.projectState.reads
        #expect(try covered().allSatisfy { !$0.contains(key) })
        #expect(try covered().count == values.count)
        #expect(coordinator.projectState.reads == before + 1)
        let output = MediaAsset(entry: values[0].journal.executions[0].placeholders[0], resolvedURL: stored.home.appendingPathComponent("lantern.png"))
        stored.editor.mediaAssets.append(output)
        #expect(try covered().allSatisfy { $0.contains(key) })
        #expect(coordinator.projectState.reads == before + 2)
        output.generationStatus = .failed("The file is gone.")
        #expect(try covered().allSatisfy { !$0.contains(key) })
    }

    @Test func allBatchesShareTheLibraryAndItsDownloadsUntilOneChanges() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let cache = stored.editor.generationBatchCoordinator.projectState
        let output = MediaAsset(id: "output", url: stored.home.appendingPathComponent("lantern.png"), type: .image, name: "Lantern")
        stored.editor.mediaAssets.append(output)
        let before = cache.reads
        for _ in 0..<3 {
            let state = try #require(cache.state(of: stored.editor))
            #expect(state.library["output"] === output && state.libraryIDs.contains("output") && state.downloads.isEmpty)
        }
        #expect(cache.reads == before + 1)
        output.pendingDownloadURL = URL(string: "https://output.invalid/result.png")
        output.generationStatus = .failed("The connection was lost.")
        #expect(cache.state(of: stored.editor)?.downloads == ["output": .failed])
        output.generationStatus = .downloading
        #expect(cache.state(of: stored.editor)?.downloads == ["output": .running])
    }

    @Test func aRequestNothingWorksOnIsPausedInTheInspector() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        for authority in [false, true] {
            let value = try snapshot([(item(stored.package), .running)], authority: authority)
            stored.editor.generationBatchCoordinator.record(value)
            let entry = try #require(value.journal.executions.first?.placeholders.first)
            let asset = MediaAsset(entry: entry, resolvedURL: stored.home.appendingPathComponent("missing.png"))
            stored.editor.mediaAssets.append(asset)
            #expect(MediaInspectorState.resolve(stored.editor.mediaInspectorFacts(asset)) == .paused)
        }
    }

    // MARK: Which shots need a lost result

    @Test func aShotNeedsAnElementOnlyWhileTheReferencesHoldNoPictureOfIt() throws {
        func bible(sheets: String) throws -> BibleData {
            try JSONDecoder().decode(BibleData.self, from: Data(#"{"props":[{"id":"red-lantern","name":"Red Lantern","sheets":\#(sheets)}]}"#.utf8))
        }
        let shots = try JSONDecoder().decode(ShotlistData.self, from: Data(#"{"shots":[{"id":"a"},{"id":"b","entity_refs":[{"kind":"prop","id":"red-lantern"}]},{"id":"c","entity_refs":[{"kind":"prop","id":"red-lantern"}]}]}"#.utf8))
        let subject = GenerationSheetSubject(kind: .prop, name: "red lantern", view: "front")
        #expect(GenerationBatchFacts.shots(needing: subject, shotlist: shots, bible: try bible(sheets: "{}"), draft: nil) == [2, 3])
        #expect(GenerationBatchFacts.shots(needing: subject, shotlist: shots, bible: try bible(sheets: #"{"front":"bible/lantern.png"}"#), draft: nil).isEmpty)
        #expect(GenerationBatchFacts.shots(needing: .init(kind: .character, name: "red lantern", view: "front"), shotlist: shots,
            bible: try bible(sheets: "{}"), draft: nil).isEmpty)
    }

    @Test func beforeTheShotListOnlyRequiredPlannedElementsCount() {
        func shot(_ id: String, _ subject: String, kind: ShotPlanningDraftV1.Obligation.Kind = .prop, required: Bool = true) -> ShotPlanningDraftV1.ShotIntent {
            .init(shotID: id, sourceMode: .generated, camera: .init(framing: .init(scale: "wide", composition: "centered", cameraView: "front"), movement: .static),
                obligations: [.init(id: "need-" + id, kind: kind, subject: subject, requirement: "Visible", required: required)])
        }
        let draft = ShotPlanningDraftV1(header: .init(projectID: "fixture", revision: 1, origin: .agentProposal, inputs: []), storyboardRevision: 1, shots: [
            shot("a", "red-lantern"), shot("b", "the Red Lantern, lit"), shot("c", "red lantern", required: false),
            shot("d", "red lanterns"), shot("e", "red lantern", kind: .look)])
        let subject = GenerationSheetSubject(kind: .prop, name: "Red lantern", view: "front")
        #expect(GenerationBatchFacts.shots(needing: subject, shotlist: nil, bible: nil, draft: draft) == [1])
        // Part of a planned name is another element.
        #expect(GenerationBatchFacts.shots(needing: .init(kind: .prop, name: "Lantern", view: "front"), shotlist: nil, bible: nil, draft: draft).isEmpty)
    }

    @Test func theRecordedObligationDecidesWhichShotLacksAnElement() async throws {
        let fixture = try await ProductionFramesFixture.make()
        defer { fixture.context.document.close() }
        let stored = try await project()
        defer { cleanup(stored) }
        let planned = try PlanningWriterIO.read(ShotPlanningDraftV1.self, at: ShotPlanningDraftV1.currentPath, dataRoot: fixture.root)
        try #require(planned.shots.count == 2)
        // The plan says "The Red Lantern", the request "Red Lantern".
        let need = ShotPlanningDraftV1.Obligation(id: "need-lantern", kind: .prop, subject: "The Red Lantern", requirement: "Visible", required: true)
        let draft = ShotPlanningDraftV1(header: planned.header, storyboardRevision: planned.storyboardRevision, shots: planned.shots.enumerated().map { index, shot in
            .init(shotID: shot.shotID, sourceMode: .generated, camera: shot.camera, obligations: index == 1 ? [need] : [])
        })
        try PlanningWriterIO.json(draft).write(to: fixture.root.appendingPathComponent(ShotPlanningDraftV1.currentPath))
        let lantern = item(stored.package, subject: "Red Lantern")
        let value = try snapshot([(lantern, .failed)])
        func missing() -> [String: [Int]] {
            GenerationBatchFacts.load(.init(home: stored.home, dataRoot: fixture.root, stateRevision: 0, snapshot: value, shotlist: nil, bible: nil,
                covered: [], coveredSketches: [], available: [], undelivered: [])).missing
        }
        func record(_ digest: String) throws {
            try StoryEvidenceStore.save(.init(expected: "A red lantern from the front.", referenceShotID: planned.shots[1].shotID,
                obligationID: need.id, obligationSHA256: digest, subject: need.subject, name: "Red Lantern", kind: "prop"),
                id: lantern.id, dataRoot: fixture.root)
        }
        #expect(missing().isEmpty)
        try record(StoryImageRequestCheck.digest(need))
        #expect(missing() == [lantern.id: [2]])
        // The plan changed since the request.
        try record(String(repeating: "0", count: 64))
        #expect(missing().isEmpty)
    }

    @Test func onlyAnAvailableResultOfTheCurrentPlanHidesAMissingFrame() async throws {
        let fixture = try await ProductionFramesFixture.make()
        defer { fixture.context.document.close() }
        let stored = try await project()
        defer { cleanup(stored) }
        let plan = try #require(ShotPlan(dataRoot: fixture.root))
        try #require(plan.projection.shots.count == 2)
        let ids = plan.projection.shots.map(\.id)
        let first = item(try package(stored.package, shot: ids[0], role: "start")), second = item(try package(stored.package, shot: ids[1], role: "start"))
        let value = try snapshot([(first, .complete), (second, .failed)], phase: "frames")
        stored.editor.generationBatchCoordinator.record(value)
        let retried = MediaAsset(id: "retried", url: stored.home.appendingPathComponent("retried.png"), type: .image,
            name: "Retried", generationInput: second.package.payload.generationInput)
        stored.editor.mediaAssets.append(retried)
        let shots = try JSONDecoder().decode(ShotlistData.self, from: JSONSerialization.data(withJSONObject: ["shots": ids.map { ["id": $0] }]))
        let cases: [(shot: Int, role: String, plan: String, offline: Bool, missing: Bool)] = [
            (0, "start", plan.fingerprint, false, true), (1, "end", plan.fingerprint, false, true), (1, "start", "older", false, true),
            (1, "start", plan.fingerprint, true, true), (1, "start", plan.fingerprint, false, false),
        ]
        for value in cases {
            retried.generationInput?.promptShotId = ids[value.shot]
            retried.generationInput?.frameRole = value.role
            retried.generationInput?.promptShotFingerprint = value.plan
            stored.editor.missingMediaRefs = value.offline ? ["retried"] : []
            let request = try #require(GenerationBatchFacts.Request(stored.editor.generationBatchCoordinator.snapshots[0], editor: stored.editor))
            let facts = GenerationBatchFacts.load(.init(home: request.home, dataRoot: fixture.root, stateRevision: 0, snapshot: request.snapshot,
                shotlist: shots, bible: nil, covered: request.covered, coveredSketches: request.coveredSketches,
                available: request.available, undelivered: request.undelivered))
            #expect(facts.missing == (value.missing ? [second.id: [2]] : [:]), "\(value)")
        }
    }

    // MARK: Title

    @Test func repricingKeepsATitleAndASubject() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let plain = item(stored.package, subject: "Red lantern"), titled = item(stored.package, title: "Night palette")
        let repriced = try stored.package.replacingPricing(estimate: GenerationPackageFixture.money(0.4), failure: nil)
        let changed = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: stored.package.payload.binding.projectKey, phase: nil, items: [titled, plain]))
            .replacingPackage(itemID: titled.id, with: repriced).replacingPackage(itemID: plain.id, with: repriced)
        #expect(changed.payload.items.map(\.title) == ["Night palette", nil])
        #expect(changed.payload.items.map(\.sheetSubject) == [nil, plain.sheetSubject])
    }

    @Test func aTitleIsOneLineOfAtMostThirtyTwoCharacters() throws {
        #expect(try ToolExecutor.batchItemTitle(nil) == nil)
        #expect(try ToolExecutor.batchItemTitle("  Night palette ") == "Night palette")
        #expect(try ToolExecutor.batchItemTitle(String(repeating: "a", count: 32))?.count == 32)
        for invalid in ["", "   ", String(repeating: "a", count: 33), "Night\npalette"] {
            #expect(throws: (any Error).self) { try ToolExecutor.batchItemTitle(invalid) }
        }
        #expect(throws: (any Error).self) { try ToolExecutor.batchItemTitle(7) }
    }

    @Test func onlyARequestWithoutSubjectAndShotNeedsATitle() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        #expect(item(stored.package).needsTitle)
        #expect(!item(stored.package, title: "Night palette").needsTitle)
        #expect(!item(stored.package, subject: "Red lantern").needsTitle)
        #expect(!item(try package(stored.package, shot: "shot-c")).needsTitle)
        let tool = try #require(ToolDefinitions.all.first { $0.name == .prepareGenerationBatch })
        let items = try #require((tool.inputSchema["properties"] as? [String: Any])?["items"] as? [String: Any])
        let variants = try #require((items["items"] as? [String: Any])?["anyOf"] as? [[String: Any]])
        #expect(variants.count == 2)
        for variant in variants {
            let title = try #require((variant["properties"] as? [String: Any])?["title"] as? [String: Any])
            #expect(title["maxLength"] as? Int == 32)
            #expect((variant["required"] as? [String])?.contains("title") == false)
        }
    }

    // MARK: Rendered

    private func write(_ color: NSColor, width: Int, height: Int, to url: URL) throws {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
    }

    /// Adds an item's recorded output to the library, with a receipt for `recorded` or for the file's own bytes.
    private func deliver(_ item: GenerationBatch.Item, in stored: Stored, snapshot: GenerationBatchStore.Snapshot, recorded: Data? = nil) throws {
        let execution = try #require(snapshot.journal.executions.first { $0.itemID == item.id })
        for entry in execution.placeholders {
            guard case .project(let path) = entry.source else { continue }
            let file = stored.home.appendingPathComponent(path)
            stored.editor.mediaAssets.append(MediaAsset(entry: entry, resolvedURL: file))
            let receipt = GenerationBatchOutput(schema: "generation-batch-output/v1", batchID: snapshot.batch.id, itemID: item.id,
                packageID: item.package.id, transactionID: execution.transactionID ?? "", asset: entry,
                sha256: FileDigest.sha256(of: try recorded ?? Data(contentsOf: file)))
            let target = stored.home.appendingPathComponent(try GenerationBatchOutput.receiptPath(
                authorization: .init(batchID: snapshot.batch.id, itemID: item.id), assetID: entry.id))
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try GenerationPackageV1.canonicalData(receipt).write(to: target)
        }
    }

    /// The dock view of `batch`, or the complete AI activity panel.
    private func show(_ stored: Stored, batch: String?, size: NSSize, scale: Double = 1) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: Group {
            if let batch {
                VStack(spacing: 0) {
                    GenerationBatchProgressView(editor: stored.editor, batchID: batch)
                    Spacer(minLength: 0)
                }
            } else {
                AgentPanelView(presentation: .activity)
            }
        }
            .environment(stored.editor).environment(\.pipelineAcceptanceProbes, true).environment(\.interfaceScale, scale))
        host.sizingOptions = []
        window.contentView = host
        window.orderFront(nil)
        return window
    }

    private func probes(_ id: String, in window: NSWindow) -> [AppRelaunchClickProbeView] {
        window.contentView.map { AgentActivityColumnAcceptance.shown(in: $0, id: id) } ?? []
    }

    private func settle(_ window: NSWindow, _ ready: () -> Bool) async throws {
        for _ in 0..<400 where !ready() {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(ready())
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func color(at point: NSPoint, in window: NSWindow) throws -> NSColor {
        let view = try #require(window.contentView)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        let row = view.isFlipped ? point.y : view.bounds.height - point.y
        return try #require(bitmap.colorAt(x: Int(point.x * scale), y: Int(row * scale))?.usingColorSpace(.deviceRGB))
    }

    /// The middle of the 64 pt picture above a tile's name.
    private func pictureCenter(_ item: GenerationBatch.Item, in window: NSWindow) throws -> NSPoint {
        let probe = try #require(probes("generation-batch.state." + item.id, in: window).first)
        let view = try #require(window.contentView)
        let frame = probe.convert(probe.bounds, to: view)
        let half = AppTheme.ComponentSize.sheetTileHeight / 2
        return NSPoint(x: frame.midX, y: view.isFlipped ? frame.minY + half : frame.maxY - half)
    }

    @Test func eachTileShowsItsOwnDecodedPictureAndNeverAWrongOrBrokenOne() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let red = item(stored.package, title: "Portrait"), blue = item(stored.package, title: "Wide")
        let swapped = item(stored.package, title: "Swapped"), broken = item(stored.package, title: "Broken")
        let items = [red, blue, swapped, broken]
        let value = try snapshot(items.map { ($0, .complete) })
        func file(_ item: GenerationBatch.Item) -> URL { stored.home.appendingPathComponent("\(Project.mediaDirectoryName)/\(item.id)-0.png") }
        try write(.red, width: 90, height: 160, to: file(red))
        try write(.blue, width: 160, height: 90, to: file(blue))
        try write(.green, width: 90, height: 90, to: file(swapped))
        try Data("not a picture".utf8).write(to: file(broken))
        try deliver(red, in: stored, snapshot: value)
        try deliver(blue, in: stored, snapshot: value)
        try deliver(swapped, in: stored, snapshot: value, recorded: Data(contentsOf: file(red)))
        try deliver(broken, in: stored, snapshot: value)
        stored.editor.generationBatchCoordinator.record(value)
        let window = show(stored, batch: value.batch.id, size: .init(width: 716, height: 420))
        defer { window.close() }
        try await settle(window) {
            items.allSatisfy { !probes("generation-batch.open.\($0.id)-0", in: window).isEmpty }
                && probes("preview.reference.image", in: window).filter { $0.acceptanceState == true }.count == 2
        }
        try await Task.sleep(for: .milliseconds(200))
        let first = try color(at: pictureCenter(red, in: window), in: window), second = try color(at: pictureCenter(blue, in: window), in: window)
        #expect(first.redComponent > 0.7 && first.blueComponent < 0.4, "\(first)")
        #expect(second.blueComponent > 0.7 && second.redComponent < 0.4, "\(second)")
        let wrong = try color(at: pictureCenter(swapped, in: window), in: window)
        #expect(!(wrong.greenComponent > 0.6 && wrong.redComponent < 0.4), "\(wrong)")
        #expect(probes("preview.reference.image", in: window).filter { $0.acceptanceState != true }.count == 2)
    }

    @Test func elevenRequestsFitTheDockWithoutScrolling() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let items = (0..<11).map { item(stored.package, title: "Look \($0 + 1)") }
        let value = try snapshot(items.map { ($0, .queued) }, phase: "bible")
        stored.editor.generationBatchCoordinator.record(value)
        // 716 pt dock without its own padding.
        let window = show(stored, batch: value.batch.id, size: .init(width: 716 - AppTheme.Spacing.md * 2, height: 380))
        defer { window.close() }
        let ids = items.map { "generation-batch.state." + $0.id }
        try await settle(window) { ids.allSatisfy { !probes($0, in: window).isEmpty } }
        for id in ids {
            let probe = try #require(probes(id, in: window).first), scroll = try #require(probe.enclosingScrollView)
            let frame = probe.convert(probe.bounds, to: scroll.contentView)
            #expect(scroll.contentView.bounds.insetBy(dx: -1, dy: -1).contains(frame), "\(id) \(frame)")
        }
    }

    @Test func fiftyRequestsScrollBelowTheirActionsAtTheLargestText() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let long = "The weathered lighthouse keeper of the northern coast"
        let items = (0..<50).map { item(stored.package, subject: long, view: "view \($0 + 1)") }
        let value = try snapshot(items.map { ($0, .queued) }, phase: "bible")
        stored.editor.generationBatchCoordinator.record(value)
        let window = show(stored, batch: value.batch.id, size: .init(width: 460, height: 300), scale: 1.5)
        defer { window.close() }
        let first = "generation-batch.state." + items[0].id, action = "generation-batch.cancel-remaining." + value.batch.id
        try await settle(window) { !probes(first, in: window).isEmpty && !probes(action, in: window).isEmpty }
        let button = try #require(probes(action, in: window).first), tile = try #require(probes(first, in: window).first)
        let view = try #require(window.contentView), scroll = try #require(tile.enclosingScrollView)
        #expect(button.enclosingScrollView == nil)
        #expect(view.bounds.contains(button.convert(button.bounds, to: view)))
        #expect(view.bounds.insetBy(dx: -4, dy: -1).contains(scroll.convert(scroll.bounds, to: view)))
        let document = try #require(scroll.documentView)
        #expect(document.frame.height > scroll.contentView.bounds.height)
        // One line of text below the picture, whatever the name's length.
        #expect(tile.bounds.height < AppTheme.ComponentSize.sheetTileHeight + AppTheme.Spacing.xs + 1.8 * AppTheme.Typography.metadata * 1.5)
    }

    @Test func theHistoryListsClosedBatchesNewestFirstAndOpensTheOneThatNeedsAttention() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let older = try snapshot([(item(stored.package, title: "First"), .failed)], phase: "bible")
        let newer = try snapshot([(item(stored.package, title: "Second"), .complete)], phase: "bible")
        let coordinator = stored.editor.generationBatchCoordinator
        coordinator.record(older)
        coordinator.record(newer)
        let earlier = AgentMessage(role: .assistant, blocks: [.text("The first look is ready.")])
        stored.editor.agentService.messages = [earlier, AgentMessage(role: .user, blocks: [.text("Make a second one.")]),
            AgentMessage(role: .assistant, blocks: [.text("The second look is ready.")])]
        let window = show(stored, batch: nil, size: .init(width: 360, height: 420))
        defer { window.close() }
        let rows = [newer, older].map { "generation-batch.row." + $0.batch.id }
        try await settle(window) { rows.map { probes($0, in: window).first?.acceptanceText } == ["collapsed", "expanded"] }
        #expect(rows.map { probes($0.replacingOccurrences(of: ".row.", with: ".row-state."), in: window).first?.acceptanceText } == ["Done", "Needs attention"])
        // One scroll: the last result, the batches, the earlier results.
        let column = ["agent.result.title"] + rows + ["agent.earlier." + earlier.id.uuidString]
        let found = column.compactMap { probes($0, in: window).first }
        try #require(found.count == column.count)
        let scroll = try #require(found[0].enclosingScrollView)
        #expect(found.allSatisfy { $0.enclosingScrollView === scroll })
        let view = try #require(window.contentView)
        let tops = found.map { probe -> CGFloat in
            let frame = probe.convert(probe.bounds, to: view)
            return view.isFlipped ? frame.minY : view.bounds.height - frame.maxY
        }
        #expect(tops == tops.sorted() && Set(tops).count == tops.count, "\(tops)")
    }

    @Test func openingTheActivityScrollsToTheNewestBatchThatNeedsAttention() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let coordinator = stored.editor.generationBatchCoordinator
        let failed = try snapshot([(item(stored.package, title: "First"), .failed)], phase: "bible")
        coordinator.record(failed)
        for index in 0..<30 { coordinator.record(try snapshot([(item(stored.package, title: "Look \(index)"), .complete)], phase: "bible")) }
        let window = show(stored, batch: nil, size: .init(width: 360, height: 420))
        defer { window.close() }
        let row = "generation-batch.row." + failed.batch.id
        try await settle(window) { probes(row, in: window).first?.acceptanceText == "expanded" && isScrolledIntoView(row, in: window) }
    }

    private func isScrolledIntoView(_ id: String, in window: NSWindow) -> Bool {
        guard let probe = probes(id, in: window).first, let scroll = probe.enclosingScrollView else { return false }
        return probe.convert(probe.bounds, to: scroll.contentView).intersects(scroll.contentView.bounds)
    }

    @Test func returningToTheActivityKeepsItsRowsAndDoesNotScrollToAKnownProblem() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let coordinator = stored.editor.generationBatchCoordinator
        let failed = item(stored.package, title: "First"), running = item(stored.package, title: "Second")
        let value = try snapshot([(failed, .failed), (running, .running)], phase: "bible")
        coordinator.record(value)
        for index in 0..<30 { coordinator.record(try snapshot([(item(stored.package, title: "Look \(index)"), .complete)], phase: "bible")) }
        let window = show(stored, batch: nil, size: .init(width: 360, height: 420))
        defer { window.close() }
        let row = "generation-batch.row." + value.batch.id
        func leaveAndReturn() async throws {
            stored.editor.agentConversationHistoryPresented = true
            try await settle(window) { probes(row, in: window).isEmpty }
            stored.editor.agentConversationHistoryPresented = false
            try await settle(window) { !probes(row, in: window).isEmpty }
            // A repeated scroll would follow the first layout.
            try await Task.sleep(for: .milliseconds(300))
            window.contentView?.layoutSubtreeIfNeeded()
        }
        try await settle(window) { isScrolledIntoView(row, in: window) }
        try await leaveAndReturn()
        #expect(probes(row, in: window).first?.acceptanceText == "expanded")
        #expect(!isScrolledIntoView(row, in: window))

        let notice = try #require(coordinator.activityNotices(projectID: stored.editor.projectId).first)
        coordinator.acknowledgeActivity(notice, projectID: stored.editor.projectId)
        var journal = value.journal
        try journal.finish(itemID: running.id, outputAssetIDs: value.journal.executions[1].placeholders.map(\.id), batch: value.batch)
        coordinator.record(.init(batch: value.batch, journal: journal, authorityAvailable: true))
        try await leaveAndReturn()
        #expect(probes("generation-batch.row-state." + value.batch.id, in: window).first?.acceptanceText == "Not finished")
        #expect(!isScrolledIntoView(row, in: window))
    }

    @Test func onlyAnOpenUnfinishedBatchRepeatsItsProgress() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let coordinator = stored.editor.generationBatchCoordinator
        let finished = try snapshot([(item(stored.package, title: "First"), .complete)], phase: "bible")
        let unfinished = try snapshot([(item(stored.package, title: "Second"), .complete), (item(stored.package, title: "Third"), .failed)], phase: "bible")
        coordinator.record(finished)
        coordinator.record(unfinished)
        // A pause opens the finished batch's row as well.
        coordinator.recordPause(batchID: finished.batch.id, reason: .hostBusy, detail: "Fixture", message: "Fixture")
        let window = show(stored, batch: nil, size: .init(width: 360, height: 420))
        defer { window.close() }
        try await settle(window) {
            [finished, unfinished].allSatisfy { !probes("generation-batch.route." + $0.batch.id, in: window).isEmpty }
        }
        #expect(probes("generation-batch.summary." + finished.batch.id, in: window).isEmpty)
        #expect(probes("generation-batch.summary." + unfinished.batch.id, in: window).map(\.acceptanceText) == ["1"])
        // The row explains its own pause; the section does not say it a second time.
        #expect(probes("generation-batch.message", in: window).isEmpty)
    }

    @Test func anErrorWithoutABatchIsShownWithoutAnyBatchAndStaysAsThePreviousMessage() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let coordinator = stored.editor.generationBatchCoordinator
        #expect(!GenerationBatchList.hasContent(stored.editor))
        coordinator.continueBatch(batchID: "no such batch", editor: stored.editor)
        #expect(GenerationBatchList.hasContent(stored.editor))
        let window = show(stored, batch: nil, size: .init(width: 360, height: 420))
        defer { window.close() }
        try await settle(window) { probes("generation-batch.message", in: window).first?.acceptanceText == "new" }
        coordinator.acknowledgeActivityError()
        try await settle(window) { probes("generation-batch.message", in: window).first?.acceptanceText == "previous" }
    }

    // MARK: Row state

    @Test func aRowShowsTheFirstStateThatAppliesAndDismissingAnAlertChangesOnlyTheAlert() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let coordinator = stored.editor.generationBatchCoordinator, projectID = stored.editor.projectId
        let failed = try snapshot([(item(stored.package), .complete), (item(stored.package), .failed)])
        let done = try snapshot([(item(stored.package), .complete), (item(stored.package), .queued)], cancelsRest: true)
        let open = try snapshot([(item(stored.package), .complete), (item(stored.package), .queued)])
        let canceled = try snapshot([(item(stored.package), .queued)], cancelsRest: true)
        for value in [failed, done, open, canceled] { coordinator.record(value) }
        func state(_ value: GenerationBatchStore.Snapshot, active: Bool = false) -> GenerationBatchRowState {
            let noticed = coordinator.activityNotices(projectID: projectID).contains { $0.batchID == value.batch.id }
            return GenerationBatchRowState(value.journal, hasNotice: noticed, isActive: active)
        }
        #expect(state(failed) == .needsAttention)
        #expect(state(failed, active: true) == .needsAttention)
        #expect(state(open, active: true) == .working)
        #expect(state(done) == .done)
        #expect(state(open) == .notFinished)
        #expect(state(canceled) == .notFinished)
        let notice = try #require(coordinator.activityNotices(projectID: projectID).first { $0.batchID == failed.batch.id })
        coordinator.acknowledgeActivity(notice, projectID: projectID)
        #expect(state(failed) == .notFinished)
        #expect(state(failed, active: true) == .working)
        #expect(state(done) == .done)
    }

    @Test func anAcknowledgedProblemReturnsOnlyWithANewProblem() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let coordinator = stored.editor.generationBatchCoordinator, projectID = stored.editor.projectId
        let failed = item(stored.package), running = item(stored.package), resumable = item(stored.package)
        let value = try snapshot([(failed, .failed), (running, .running), (resumable, .resumable)])
        coordinator.record(value)
        let notice = try #require(coordinator.activityNotices(projectID: projectID).first)
        coordinator.acknowledgeActivity(notice, projectID: projectID)
        var journal = value.journal
        try journal.finish(itemID: running.id, outputAssetIDs: value.journal.executions[1].placeholders.map(\.id), batch: value.batch)
        coordinator.record(.init(batch: value.batch, journal: journal, authorityAvailable: true))
        #expect(coordinator.activityNotices(projectID: projectID).isEmpty)
        // The same request runs again and fails again.
        try journal.resumeRecordedJob(itemID: resumable.id)
        coordinator.record(.init(batch: value.batch, journal: journal, authorityAvailable: true))
        #expect(coordinator.activityNotices(projectID: projectID).isEmpty)
        try journal.stop(itemID: resumable.id, state: .blocked, detail: "The status could not be read.")
        coordinator.record(.init(batch: value.batch, journal: journal, authorityAvailable: true))
        #expect(coordinator.activityNotices(projectID: projectID).map(\.problems) == [[failed.id, resumable.id]])
    }

    @Test func progressOnOtherRequestsIsNoNewNotice() {
        func notice(_ revision: Int, pause: GenerationBatchCoordinator.Pause? = nil, problems: Set<String>) -> GenerationBatchCoordinator.ActivityNotice {
            .init(batchID: "batch", revision: revision, pause: pause, needsAttention: pause != nil, failed: true, refused: false, problems: problems)
        }
        let first = notice(1, problems: ["first"])
        #expect(first.isNew(after: nil))
        #expect(!notice(2, problems: ["first"]).isNew(after: first))
        #expect(notice(3, problems: ["first", "second"]).isNew(after: first))
        let pause = GenerationBatchCoordinator.Pause(reason: .hostBusy, detail: "Fixture")
        #expect(notice(4, pause: pause, problems: ["first"]).isNew(after: first))

        // A row the user closed stays closed, and the scroll moves once per problem.
        var state = GenerationBatchListState()
        state.attend(to: [first], error: nil, batchIDs: ["batch"])
        #expect(state.openRows == ["batch"] && state.target?.id == "batch")
        state.openRows = []
        state.target = nil
        state.attend(to: [notice(2, problems: ["first"])], error: nil, batchIDs: ["batch"])
        #expect(state.openRows.isEmpty && state.target == nil)
        state.attend(to: [], error: nil, batchIDs: ["batch"])
        state.attend(to: [first], error: nil, batchIDs: ["batch"])
        #expect(state.openRows == ["batch"] && state.target?.id == "batch")
    }

    // MARK: Actions

    @Test func aRunningBatchOffersToCancelItsRemainingRequests() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let coordinator = stored.editor.generationBatchCoordinator
        let value = try snapshot([(item(stored.package), .running), (item(stored.package), .queued)])
        coordinator.record(value)
        // Holds the batch active without reaching a provider.
        coordinator.catalogReadiness = { _ = try? await Task.sleep(for: .seconds(60)) }
        coordinator.start(batchID: value.batch.id, editor: stored.editor)
        defer { coordinator.cancelForClose() }
        try #require(coordinator.activeBatchID == value.batch.id)
        let window = show(stored, batch: value.batch.id, size: .init(width: 460, height: 300))
        defer { window.close() }
        try await settle(window) { probes("generation-batch.cancel-remaining." + value.batch.id, in: window).first?.acceptanceState == true }
        #expect(probes("generation-batch.continue." + value.batch.id, in: window).isEmpty)
    }

    @Test func aBlockedContinueNamesItsReason() async throws {
        let stored = try await project()
        defer { cleanup(stored) }
        let data = stored.home.appendingPathComponent("pipeline")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try Data("project: demo\nmode: beat\n".utf8).write(to: data.appendingPathComponent(PipelineLayout.projectFile))
        let root = try #require(DataRootResolver.dataRoot(of: stored.home))
        let coordinator = stored.editor.generationBatchCoordinator
        let value = try snapshot([(item(stored.package), .queued)])
        #expect(coordinator.canContinue(value, editor: stored.editor))
        let lease = try #require(stored.editor.pipelinePhaseRunCoordinator.beginMutation(projectRoot: root, label: "Fixture edit"))
        #expect(coordinator.continueBlockReason(editor: stored.editor) == "Waiting for other pipeline work.")
        #expect(!coordinator.canContinue(value, editor: stored.editor))
        stored.editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: root, id: lease)
        #expect(coordinator.continueBlockReason(editor: stored.editor) == nil)
    }

    @Test func gridRowsReadLeftToRightAndListRowsTopDown() {
        let tile = NSRect(x: 0, y: 10, width: 88, height: 80), right = tile.offsetBy(dx: 96, dy: 0), below = tile.offsetBy(dx: 0, dy: 88)
        #expect(ProductionVisualSourcesDriver.reads(tile, before: right, flipped: true))
        #expect(!ProductionVisualSourcesDriver.reads(right, before: tile, flipped: true))
        #expect(ProductionVisualSourcesDriver.reads(right, before: below, flipped: true))
        #expect(!ProductionVisualSourcesDriver.reads(below, before: right, flipped: true))
        #expect(ProductionVisualSourcesDriver.reads(below, before: right, flipped: false))
        #expect(!ProductionVisualSourcesDriver.reads(tile, before: tile, flipped: true))
    }
}
