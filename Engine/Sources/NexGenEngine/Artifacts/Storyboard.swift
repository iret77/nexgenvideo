/// A step's function within its section.
public enum StepFunction: String, Codable, Sendable, CaseIterable {
    case story
    case moodInsert = "mood-insert"
    case performance
    case cutaway
    case structuralAnchor = "structural-anchor"
    case transition
}
