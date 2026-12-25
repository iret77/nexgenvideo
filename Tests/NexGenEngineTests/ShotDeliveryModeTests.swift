import Testing
@testable import NexGenEngine

@Suite("Shot delivery modes")
struct ShotDeliveryModeTests {
    @Test("only the explicit image plus timeline contract resolves as an animated still")
    func resolvesAnimatedStillContract() {
        let still = executionShot(
            requirement: GenerationRequirementV1(
                modalityID: "image",
                modeIDs: [ShotDeliveryModeResolverV1.timelineAnimatedStillModeID],
                visibleEntityCount: 0
            )
        )
        let ordinaryImage = executionShot(
            requirement: GenerationRequirementV1(
                modalityID: "image",
                modeIDs: ["text_to_image"],
                visibleEntityCount: 0
            )
        )
        let video = executionShot(
            requirement: GenerationRequirementV1(
                modalityID: "video",
                modeIDs: ["text_to_video"],
                visibleEntityCount: 0
            )
        )

        #expect(ShotDeliveryModeResolverV1.resolve(still) == .timelineAnimatedStill)
        #expect(ShotDeliveryModeResolverV1.resolve(ordinaryImage) == nil)
        #expect(ShotDeliveryModeResolverV1.resolve(video) == .providerVideo)
    }

    private func executionShot(
        requirement: GenerationRequirementV1
    ) -> ExecutionShotV1 {
        ExecutionShotV1(
            id: "s001",
            sourceMode: .generated,
            startState: .init(summary: "Opening state."),
            endState: .init(summary: "Closing state."),
            primaryAction: "Hold the composition.",
            camera: .init(movementID: "static"),
            renderability: .green,
            acceptance: [
                .init(
                    id: "composition",
                    requirement: "The composition matches.",
                    severity: "required"
                ),
            ],
            generationRequirement: requirement
        )
    }
}
