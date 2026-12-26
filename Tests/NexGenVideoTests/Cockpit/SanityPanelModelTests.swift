import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("Sanity panel model")
struct SanityPanelModelTests {
    @Test("one line per rule, errors first, with the numbers of all shots it concerns")
    func rules() throws {
        let data = try JSONDecoder().decode(SanityData.self, from: Data(#"""
        {"shot_ids": ["a", "b", "c"], "findings": [
          {"code": "VISUAL_REDUNDANCY", "shot_id": "c", "related_shot_ids": ["b"], "message": "first"},
          {"code": "VISUAL_REDUNDANCY", "shot_id": "b", "related_shot_ids": ["a"], "message": "second"},
          {"code": "SECTION_NO_ARC", "shot_id": null, "related_shot_ids": [], "message": "third"},
          {"code": "MODE_MISMATCH", "shot_id": null, "related_shot_ids": [], "message": "fourth"}
        ]}
        """#.utf8))
        #expect(data.rules.map(\.line) == [
            "The plan uses another mode than the Brief.",
            "Shots 1, 2 and 3: the same picture again: same place, same size.",
            "This part stays at one distance.",
        ])
        #expect(data.rules.map(\.messages) == [["fourth"], ["first", "second"], ["third"]])
        #expect(data.rules.map(\.shotID) == [nil, "c", nil])
        #expect(data.rules.map(\.shotNumber) == [nil, 3, nil])
        // Only an error is a problem.
        #expect(data.summary == "1 problem, 2 notes")
    }
}
