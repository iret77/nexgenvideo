import SwiftUI

extension ProductionShotPicture {
    /// The image viewer shows frames and sketches; footage and placeholders have no image to open.
    func viewerImage(shotID: String, number: Int, home: URL) -> ProductionImage? {
        switch self {
        case .frame(let value), .sketch(let value):
            ProductionImage(id: "production.shot." + shotID, home: home, root: value.root, path: value.path,
                            title: "Shot \(number) · \(name)", group: shotID, sha256: value.sha256)
        case .footage, .missing, .unavailable: nil
        }
    }

    /// What help and VoiceOver say about the picture on screen.
    func description(number: Int, shown: FilmTileView.Picture) -> String {
        let state = if case .unavailable = shown { Self.unavailable("").name } else { name }
        let reason: String? = if case .unavailable(let text) = self { text } else { nil }
        return ["Shot \(number)", state, reason].compactMap { $0 }.joined(separator: ", ")
    }
}

/// The picture of a shot in a review card. A frame or sketch opens in the image viewer.
struct ProductionShotPictureFace<Face: View>: View {
    let shotID: String
    let number: Int
    let picture: ProductionShotPicture
    let home: URL
    let backLabel: String
    let probe: String
    /// The images the viewer can step through; only this one when empty.
    var images: [ProductionImage] = []
    @ViewBuilder let face: (FilmTileView.Picture) -> Face

    var body: some View {
        ProductionPictureView(content: picture.content, probe: probe + ".picture") { shown in
            let description = picture.description(number: number, shown: shown)
            if let image = picture.viewerImage(shotID: shotID, number: number, home: home) {
                ProductionPictureOpenButton(image: image, backLabel: backLabel, probe: probe, images: images,
                                            description: description) { face(shown) }
            } else {
                face(shown).help(description)
                    .accessibilityElement(children: .ignore).accessibilityLabel(description)
            }
        }
    }
}
