public enum EngineContract {
    /// Current host-pack binary contract; bump when any boundary type changes shape.
    public static let current = 14
    /// Contract 14 removes the pack sanity registry, so EngineRegistry has a new layout and older packs cannot load.
    public static let minimumCompatible = 14
}
