import Foundation

/// The project a new one replaces. It sits in the Trash before anything is written to its place.
struct ReplacedProject {
    enum ReplaceError: LocalizedError {
        case open(String)
        case cannotTrash(String)

        var errorDescription: String? {
            switch self {
            case .open(let name): "“\(name)” is open and can't be replaced."
            case .cannotTrash(let name): "“\(name)” couldn't be moved to the Trash, so it wasn't replaced."
            }
        }

        var recoverySuggestion: String? { "Choose another name or folder for the new project." }
    }

    typealias Trash = (URL) throws -> URL?

    let url: URL
    private let trashed: URL?
    private let trash: Trash

    /// Returns nil when nothing is there to replace.
    static func moveToTrash(_ url: URL, isOpen: Bool, trash: @escaping Trash = ReplacedProject.systemTrash) throws -> ReplacedProject? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let name = url.deletingPathExtension().lastPathComponent
        guard !isOpen else { throw ReplaceError.open(name) }
        let trashed: URL?
        do { trashed = try trash(url) } catch {
            Log.project.error("couldn't move the replaced project to the Trash: \(error.localizedDescription)")
            throw ReplaceError.cannotTrash(name)
        }
        guard !FileManager.default.fileExists(atPath: url.path) else { throw ReplaceError.cannotTrash(name) }
        return ReplacedProject(url: url, trashed: trashed, trash: trash)
    }

    /// Puts the project back after creating the new one failed. What the failed attempt left goes to the Trash.
    func restore() throws {
        guard let trashed else { throw CocoaError(.fileNoSuchFile) }
        if FileManager.default.fileExists(atPath: url.path) { _ = try trash(url) }
        try FileManager.default.moveItem(at: trashed, to: url)
    }

    static func systemTrash(_ url: URL) throws -> URL? {
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }
}
