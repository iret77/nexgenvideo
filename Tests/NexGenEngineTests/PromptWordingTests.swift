import Foundation
import Testing
@testable import NexGenEngine

/// Verdicts are read from `finished-prompt-check/verdicts.json`, each written before its rule (#1572).
@Suite("Prompt wording")
struct PromptWordingTests {
    private struct Verdicts: Decodable {
        struct Case: Decodable {
            let id: String
            let medium: String
            let prompt: String
            let code: String?
            /// The rule cannot decide: a reading task, never a refusal.
            let reading: Bool?
        }

        let cases: [Case]
    }

    @Test func everyPromptGetsItsExpectedVerdict() throws {
        let url = try #require(Bundle.module.url(forResource: "verdicts", withExtension: "json",
                                                 subdirectory: "Fixtures/finished-prompt-check"))
        let cases = try JSONDecoder().decode(Verdicts.self, from: Data(contentsOf: url)).cases
        #expect(cases.count == 227)
        for value in cases {
            let checks = value.medium == "image" ? PromptLinter.WordingCheck.allCases : PromptLinter.WordingCheck.always
            let found = PromptLinter.lintWording(value.prompt, checks: checks)
            #expect(found.map(\.check.rawValue) == [value.code].compactMap { $0 }, "\(value.id): \(value.prompt)")
            #expect(found.allSatisfy { $0.isCertain == (value.reading != true) }, "\(value.id): \(value.prompt)")
        }
    }

    @Test func aFindingNamesTheExactWordsAndWhatIsUnclear() {
        #expect(PromptLinter.lintWording("Painter's easel: the fox painted\nin rear view, soft light.")
            == [.init(check: .paintedView, passage: "painted in rear view", subject: "from behind")])
        #expect(PromptLinter.lintWording("Dusk light. A poster hangs on the brick wall.")
            == [.init(check: .pictureContent, passage: "A poster hangs on the brick wall.", subject: "poster")])
        #expect(PromptLinter.lintWording("The fox sketched from its left side.")
            == [.init(check: .paintedView, passage: "sketched from its left", subject: "from the left")])
        #expect(PromptLinter.lintWording("From behind, draw Mia at the window.")
            == [.init(check: .paintedView, passage: "From behind, draw Mia", subject: "from behind")])
        #expect(PromptLinter.lintWording("Draw a side view of the car.")
            == [.init(check: .paintedView, passage: "Draw a side view", subject: "in side view")])
    }

    /// "Paint" is right when something painted is meant to be seen, so without a view it is a question, never a refusal.
    @Test func anOrderToPaintWithoutAViewIsAQuestion() {
        #expect(PromptLinter.lintWording("Night street. Paint the wall blue, soft light.")
            == [.init(check: .paintedView, passage: "Paint the wall blue, soft light", isCertain: false)])
    }

    @Test func aGermanOrderToPaintAViewIsFoundToo() {
        for (text, passage, view) in [("Male den Fuchs von hinten.", "Male den Fuchs von hinten", "from behind"),
                                      ("Der Fuchs, von oben gezeichnet.", "von oben gezeichnet", "from above")] {
            #expect(PromptLinter.lintWording(text, checks: [.paintedView])
                == [.init(check: .paintedView, passage: passage, subject: view)])
        }
        for text in ["Mal sie von hinten.", "Bitte mal sie schräg von hinten.", "Zeichne sie im Profil.", "Rendere sie von hinten.",
                     "Render sie von hinten.", "Male sie von links.", "Zeichne sie von rechts."] {
            #expect(PromptLinter.lintWording(text, checks: [.paintedView]).map(\.isCertain) == [true], "\(text)")
        }
        for text in ["Wir sehen den Fuchs von hinten.", "Zeig sie mal von hinten.", "Zeig sie bitte mal von hinten.",
                     "Kannst du sie bitte mal von hinten zeigen?", "Male den Raum mit Licht von links.", "Zeig mal die Frau von hinten.",
                     "Male die Szene so, dass man sie von hinten sieht."] {
            #expect(PromptLinter.lintWording(text, checks: [.paintedView]).isEmpty, "\(text)")
        }
    }

    @Test(arguments: neverRefused)
    func paintInItsOwnRightIsNeverRefused(text: String) {
        let isRefused = PromptLinter.lintWording(text, checks: [.paintedView]).contains(where: \.isCertain)
        #expect(!isRefused)
    }

    @Test(arguments: alwaysRefused)
    func aPaintedViewIsAlwaysRefused(text: String) {
        #expect(PromptLinter.lintWording(text, checks: [.paintedView]).map(\.isCertain) == [true])
    }

    /// Something is painted, somebody paints, or the view belongs to another part of the sentence.
    private static let neverRefused: [String] = [
        "Paint the side-view mirror red.",
        "Paint the wall blue while the scene is shot from behind.",
        "Paint the wall blue while she is filmed in close-up from behind.",
        "The wall is painted blue, a woman in profile.",
        "Zwei Kinder malen am Tisch, von links kommt ihre Mutter ins Bild.",
        "From behind, draw two pistols from your belt.",
        "The wall is painted blue behind a woman in profile.",
        "The wall is painted blue and a woman stands in profile.",
        "The doors are painted red, the singer walks past in profile.",
        "A painted backdrop hangs behind the singer, who is seen in profile.",
        "Her face is painted white, the camera moves in from the left side.",
        "Her nails are painted black; she turns away from us.",
        "A freshly painted fence runs along the road, a boy leans on it with his back to the camera.",
        "The boat is painted green and yellow, and an old man steers it, seen from behind.",
        "The car is painted black, camera from a low angle.",
        "The hall is painted in pale blue while a dancer turns in profile at the window.",
        "An old sign, painted by hand, swings above the door, the singer below it in profile.",
        "Paint the wall blue, the woman in profile.",
        "Paint the door red and follow her in profile.",
        "Paint the wall blue as a woman enters in profile.",
        "Paint the wall blue, then film her from behind.",
        "He draws his gun from behind his back.",
        "She draws the curtain and light falls from the left side.",
        "The crowd draws closer from behind.",
        "A horse-drawn carriage from behind, dust in the air.",
        "A woman paints a mural, the camera behind her, her back to the camera.",
        "A painter paints at an easel, seen from behind.",
        "The girl draws a circle in the sand, filmed from above.",
        "A boy draws with chalk on the pavement, shot from above.",
        "Two children paint a wall, the camera looks at them from behind.",
        "She is painting her nails, in profile, at the window.",
        "He is painting the fence, camera from the left side.",
        "An artist is drawing a portrait of the singer in profile.",
        "The mural depicts a sailor in profile.",
        "The painting shows her from behind.",
        "A framed drawing of the singer in profile hangs on the wall.",
        "The poster depicts the band from behind.",
        "The singer stands before a painted canvas that shows the sea from above.",
        "The rendered building stands on the left side of the frame.",
        "The bridge is rendered in soft light, a cyclist crosses from the left side.",
        "A rendered map of the city from above glows on the screen.",
        "Wasser malt Muster in den Sand, von links zieht Nebel auf.",
        "Sie malt ein Bild, von hinten fällt Licht auf die Leinwand.",
        "Ein gemaltes Schild hängt über der Tür, von rechts kommt ein Mann.",
        "Der Zaun ist frisch gemalt, die Kamera steht hinter ihr.",
        "Ein Junge zeichnet mit Kreide, die Kamera filmt von oben.",
        "Er malt im Profil sitzend an seiner Staffelei.",
        "Die Sonne malt Streifen auf den Boden, Licht von links.",
        "Zeichne den Raum mit Sonne von rechts.",
        "The fence is painted white, three horses in profile behind it.",
        "Her cheeks are painted with stripes; three-quarter view of her face.",
        "The actor's face is painted in war colours, close-up in profile.",
        "Paint drips from the ceiling, a man in profile looks up.",
        "Fresh paint on the wall, a woman from behind.",
        "Paint cans on the left side, a woman in profile.",
        "The scene is lit from behind, painted sets in the background.",
        "Hand-painted tiles cover the floor, shot from above.",
        "Draw the blinds, sunlight from the left side.",
        "Draw the curtains while she stands in profile.",
        "Dusk draws in from behind the hills.",
        "The train draws into the station from the left side.",
        "The crowd is drawn to the stage, seen from behind.",
        "She is drawn towards the light, her back to the camera.",
        "The soldier's sword is drawn, he turns in profile.",
        "Lines are drawn on the court, a player from behind.",
        "The path is sketched in chalk, a child in profile hops along it.",
        "The room is depicted as cold and empty, a chair with its back to us.",
        "Paint the shutters blue, then cut to the driver in profile.",
        "Paint the actor's face white and photograph him in profile.",
        "The wall is painted black to frame a dancer in profile.",
        "Paint the wall white, keeping the child in profile.",
        "Paint the actor's face blue, shot in close-up from behind.",
        "Paint the barn door green, filmed in a wide shot from above.",
        "Paint the left wing of the plane red, photographed in close-up from below.",
        "Render her face with a warm key from the right.",
        "Render the hallway with shadows stretching from the left.",
        "Render the dancer with a softbox from above.",
        "A charcoal portrait is drawn on the wall in profile.",
        "Paint her portrait on the canvas in profile.",
        "A child whispers “Paint her from behind” to the portrait artist.",
        "The sign reads “Draw a side view of the engine.”",
        "Male die Wand weiß und zeige sie von vorne.",
        "Zeichne ein Kreuz auf die Tafel, von hinten gefilmt.",
        "Male das Tor schwarz, die Kamera blickt von oben auf den Hof.",
        "A portrait of the queen, painted in profile, hangs above the fireplace she walks past.",
        "A man in painted skeleton make-up leans in from the right.",
        "Draw the blinds to block the glare from the left.",
        "From behind, draw the heavy velvet curtains shut.",
        "She starts by painting the fence from the left side.",
        "Two men begin by painting the wall from above.",
        "Start by painting the wall blue, then film her from behind.",
        "Draw an arrow from over his shoulder.",
        "Start by drawing an arrow from over his shoulder.",
        "Paint the wall blue, filmed from over her shoulder.",
        "A satchel hangs from over her shoulder, painted flowers on it.",
        "Paint the bar from behind the counter.",
        "Draw a shot of whiskey from behind the bar.",
        "Ein Drache ist seitlich auf den Van gemalt.",
        "Male die Wand seitlich blau.",
        "Zeig, wie du die Wand von oben malst.",
        "Achte darauf, dass du das Licht von links zeichnest.",
    ]

    private static let alwaysRefused: [String] = [
        "Paint her from behind.",
        "Paint the woman from behind.",
        "Paint her as a knight from behind.",
        "Paint the singer walking along the beach from behind.",
        "Paint a woman in a long red coat, standing at the pier, from behind.",
        "Draw the band on stage from above.",
        "Draw the hero in the rain from behind, wet asphalt, neon light.",
        "Render the old man in the armchair in profile.",
        "Sketch both sisters from behind.",
        "Illustrate him from the back.",
        "Please paint her from behind.",
        "Now paint the woman from behind, holding an umbrella.",
        "Regenerate the image and paint her from behind.",
        "The main character should be painted from behind.",
        "She must be drawn from behind.",
        "The singer, painted from behind, walks along the pier.",
        "A woman drawn from behind on an empty street.",
        "A girl rendered in profile, soft light.",
        "Wide shot of the pier, the woman painted from behind.",
        "Depict the crowd from above.",
        "Portray the two dancers in profile.",
        "Paint only her silhouette from behind.",
        "Paint Mia from behind.",
        "Paint the two of them from behind.",
        "Paint her back view.",
        "Draw them with their backs to the camera.",
        "Draw the woman facing away.",
        "Redraw the shot so the woman is painted from behind.",
        "Same scene, but paint her from behind.",
        "This time paint her from behind.",
        "Keep everything, only paint the woman from behind.",
        "Male sie von hinten.",
        "Male die Hauptfigur von hinten.",
        "Bitte male die Frau im roten Mantel von hinten.",
        "Zeichne die Frau mit Sonnenbrille von hinten.",
        "Malt den Fuchs von hinten.",
        "Die Frau soll von hinten gemalt werden.",
        "Eine Frau, von hinten gezeichnet, am Strand.",
        "Male sie im Mondlicht von hinten.",
        "In panel three paint her from behind.",
        "In the final shot paint her from behind.",
        "For this frame paint her from behind.",
        "Im nächsten Bild mal sie von hinten.",
        "Paint Élodie from behind.",
        "Gently paint the mother in profile as she hums to the baby.",
        "Render the villain from a three-quarter back angle, cape settling around his boots.",
        "The cyclist should be rendered head-on, sweat flying.",
        "Male die Mutter und das Kind von hinten.",
        "Stelle den Koch dar, indem du ihn von hinten am Herd malst.",
        "Der Wanderer wird seitlich gezeichnet, klein vor dem Gletscher.",
        "Paint a shot of the mechanic from underneath the car.",
        "Start by painting the diver from below, silhouetted against the surface.",
        "Paint him from over her shoulder as he reads the letter.",
        "Draw him from over the driver's left shoulder.",
    ]
}
