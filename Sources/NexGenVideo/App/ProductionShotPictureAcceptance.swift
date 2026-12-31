import AppKit
import NexGenEngine

/// Opens the picture of a shot from a review surface and returns to it.
@MainActor
enum ProductionShotPictureAcceptance {
    static func inspect(control: String, shotID: String, board: StoryboardBundleSnapshot, home: URL, dataRoot: URL,
                        driver: ProductionVisualSourcesDriver, in window: NSWindow) async throws {
        guard let index = board.timing.shots.firstIndex(where: { $0.id == shotID }),
              let sketch = board.timing.shots[index].moments.first?.asset?.image else {
            throw GateBlocked("The shot whose picture is opened has no sketch: " + shotID)
        }
        try await driver.wait("shot picture shows its sketch " + control, seconds: 30) { driver.text(control, in: window) == sketch.path }
        let image = ProductionImage(id: "production.shot." + shotID, home: home, root: dataRoot, path: sketch.path,
            title: "Shot \(index + 1)", group: shotID, sha256: sketch.sha256)
        try await ProductionImageViewerAcceptance.inspect(control: control, image: image, driver: driver, in: window,
            captureLabel: "shot-picture-fit")
    }
}
