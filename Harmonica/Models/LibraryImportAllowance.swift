import Foundation

struct LibraryImportAllowance {
    static let freeSongCount = 5
    static let storageKey = "libraryImport.successfulCount"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func count(persistedImports: Int) -> Int {
        let legacyCount = defaults.integer(forKey: Self.storageKey)
        let count = max(legacyCount, persistedImports)
        if count > legacyCount {
            defaults.set(count, forKey: Self.storageKey)
        }
        return count
    }
}
