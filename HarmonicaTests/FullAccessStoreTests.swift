import StoreKitTest
import XCTest
@testable import Harmonica

final class FullAccessStoreTests: XCTestCase {
    @MainActor
    func testRefreshRequestedDuringOldReadPublishesFreshEntitlement() async {
        let oldReadStarted = expectation(description: "Old entitlement read started")
        let newReadRequested = expectation(description: "New entitlement read requested")
        let newReadStarted = expectation(description: "New entitlement read started")
        let (answers, answersInput) = AsyncStream.makeStream(of: Bool.self)
        var iterator = answers.makeAsyncIterator()
        var reads = 0
        let store = FullAccessStore(readEntitlement: {
            reads += 1
            if reads == 1 {
                oldReadStarted.fulfill()
            } else {
                newReadStarted.fulfill()
            }
            return await iterator.next() ?? false
        }, startObserving: false)

        let first = Task { await store.refreshEntitlement() }
        await fulfillment(of: [oldReadStarted], timeout: 2)
        let second = Task {
            newReadRequested.fulfill()
            await store.refreshEntitlement()
        }
        await fulfillment(of: [newReadRequested], timeout: 2)
        answersInput.yield(false)
        await fulfillment(of: [newReadStarted], timeout: 2)
        XCTAssertFalse(store.hasCheckedEntitlement)

        answersInput.yield(true)
        answersInput.finish()
        await first.value
        await second.value
        XCTAssertEqual(reads, 2)
        XCTAssertTrue(store.hasCheckedEntitlement)
        XCTAssertTrue(store.hasFullAccess)
    }

    @MainActor
    func testLocalPurchaseUnlocksAndRestoresEntitlement() async throws {
        let configurationURL = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "FullAccess", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: configurationURL)
        session.disableDialogs = true
        session.clearTransactions()
        defer { session.clearTransactions() }

        let store = FullAccessStore()
        await store.loadProduct()
        XCTAssertEqual(store.product?.id, FullAccessStore.productID)
        XCTAssertFalse(store.hasFullAccess)

        await store.purchase()
        XCTAssertTrue(store.hasFullAccess, store.errorMessage ?? "Purchase did not unlock full access")

        let restoredStore = FullAccessStore()
        await restoredStore.restore()
        XCTAssertTrue(restoredStore.hasFullAccess)
    }

    @MainActor
    func testManualProductLoadRetryClearsStaleRestoreError() async {
        struct ProductLoadFailure: LocalizedError {
            var errorDescription: String? { "Store temporarily unavailable." }
        }

        let store = FullAccessStore(
            readEntitlement: { false },
            fetchProduct: { throw ProductLoadFailure() },
            syncAppStore: {},
            startObserving: false
        )

        await store.restore()
        XCTAssertEqual(store.errorMessage, "No full-access purchase was found for this Apple Account.")

        await store.loadProduct()
        XCTAssertEqual(store.errorMessage, "No full-access purchase was found for this Apple Account.")
        XCTAssertEqual(store.productErrorMessage, "Could not load the purchase: Store temporarily unavailable.")

        await store.loadProduct(clearActionError: true)
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.productErrorMessage, "Could not load the purchase: Store temporarily unavailable.")
    }
}
