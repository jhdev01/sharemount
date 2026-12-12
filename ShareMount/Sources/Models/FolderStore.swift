import Foundation
import Combine

/// The configured linked folders (see `LinkedFolder`). Persists to UserDefaults.
final class FolderStore: ObservableObject {
    static let shared = FolderStore()

    @Published private(set) var folders: [LinkedFolder] = []

    private let key = "folders.v1"
    private let defaults = UserDefaults.standard

    private init() {
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode([LinkedFolder].self, from: data) {
            folders = decoded
        }
    }

    func replaceAll(_ newFolders: [LinkedFolder]) {
        folders = newFolders
        if let data = try? JSONEncoder().encode(newFolders) {
            defaults.set(data, forKey: key)
        }
    }

    func add(_ folder: LinkedFolder) {
        replaceAll(folders + [folder])
    }

    func mutate(_ id: LinkedFolder.ID, _ change: (inout LinkedFolder) -> Void) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        var copy = folders
        change(&copy[index])
        replaceAll(copy)
    }

    func remove(_ id: LinkedFolder.ID) {
        replaceAll(folders.filter { $0.id != id })
    }
}
