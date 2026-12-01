import XCTest
@testable import Harmonica

@MainActor
final class LibraryImportAllowanceTests: XCTestCase {
    func testCountsOnlySuccessfulImportsAndPreservesLimitAfterDeletion() throws {
        let suite = "LibraryImportAllowanceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let allowance = LibraryImportAllowance(defaults: defaults)

        XCTAssertEqual(allowance.count(persistedImports: 0), 0)
        for count in 1...LibraryImportAllowance.freeSongCount {
            XCTAssertEqual(allowance.count(persistedImports: count), count)
        }
        XCTAssertEqual(allowance.count(persistedImports: 0), 5)
        XCTAssertEqual(LibraryImportAllowance(defaults: defaults).count(persistedImports: 1), 5)
    }

    func testExistingLibrarySongsSeedAllowanceWhenUpgrading() throws {
        let suite = "LibraryImportAllowanceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let allowance = LibraryImportAllowance(defaults: defaults)
        XCTAssertEqual(allowance.count(persistedImports: 5), 5)
        XCTAssertEqual(allowance.count(persistedImports: 2), 5)
    }
}
