import Combine
import StoreKit

@MainActor
final class FullAccessStore: ObservableObject {
    // Create this non-consumable product in App Store Connect before release.
    static let productID = "com.kosukobo.Harmonica.fullunlock"

    @Published private(set) var product: Product?
    @Published private(set) var hasFullAccess = false
    @Published private(set) var hasCheckedEntitlement = false
    @Published private(set) var isBusy = false
    @Published private(set) var isLoadingProduct = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var productErrorMessage: String?

    private let readEntitlement: @MainActor () async -> Bool
    private let fetchProduct: @MainActor () async throws -> Product?
    private let syncAppStore: @MainActor () async throws -> Void
    private var startupTask: Task<Void, Never>?
    private var productLoadTask: Task<Void, Never>?
    private var transactionUpdatesTask: Task<Void, Never>?
    private var entitlementRefreshTask: Task<Void, Never>?
    private var entitlementRefreshRequested = false

    init(
        readEntitlement: (@MainActor () async -> Bool)? = nil,
        fetchProduct: (@MainActor () async throws -> Product?)? = nil,
        syncAppStore: (@MainActor () async throws -> Void)? = nil,
        startObserving: Bool = true
    ) {
        self.readEntitlement = readEntitlement ?? Self.readCurrentEntitlement
        self.fetchProduct = fetchProduct ?? Self.fetchCurrentProduct
        self.syncAppStore = syncAppStore ?? { try await AppStore.sync() }
        guard startObserving else { return }
        startupTask = Task { [weak self] in
            guard let self else { return }
            await self.refreshEntitlement()
            guard !Task.isCancelled else { return }
            await self.loadProduct()
        }
        transactionUpdatesTask = Task { [weak self] in
            for await update in Transaction.updates {
                guard let self, !Task.isCancelled else { return }
                if case .verified(let transaction) = update,
                   transaction.productID == Self.productID {
                    await self.refreshEntitlement()
                    await transaction.finish()
                }
            }
        }
    }

    deinit {
        startupTask?.cancel()
        productLoadTask?.cancel()
        transactionUpdatesTask?.cancel()
        entitlementRefreshTask?.cancel()
    }

    func loadProduct(clearActionError: Bool = false) async {
        if clearActionError {
            errorMessage = nil
        }
        if let existing = productLoadTask {
            await existing.value
            return
        }
        if clearActionError {
            productErrorMessage = nil
        }
        isLoadingProduct = true
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                self.product = try await self.fetchProduct()
                if self.product == nil {
                    self.productErrorMessage = "The purchase is not available yet. Please try again later."
                } else {
                    self.productErrorMessage = nil
                }
            } catch {
                self.productErrorMessage = "Could not load the purchase: \(error.localizedDescription)"
            }
        }
        productLoadTask = task
        await task.value
        productLoadTask = nil
        isLoadingProduct = false
    }

    private static func fetchCurrentProduct() async throws -> Product? {
        try await Product.products(for: [Self.productID])
            .first(where: { $0.type == .nonConsumable })
    }

    func refreshEntitlement() async {
        entitlementRefreshRequested = true
        if let task = entitlementRefreshTask {
            await task.value
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.entitlementRefreshTask = nil }
            while self.entitlementRefreshRequested && !Task.isCancelled {
                self.entitlementRefreshRequested = false
                let entitled = await self.readEntitlement()
                guard !Task.isCancelled else { return }
                if !self.entitlementRefreshRequested {
                    self.hasFullAccess = entitled
                    self.hasCheckedEntitlement = true
                }
            }
        }
        entitlementRefreshTask = task
        await task.value
    }

    private static func readCurrentEntitlement() async -> Bool {
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result,
               transaction.productID == Self.productID,
               transaction.revocationDate == nil {
                return true
            }
        }
        return false
    }

    func purchase() async {
        guard !isBusy else { return }
        errorMessage = nil
        guard let product else {
            await loadProduct()
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            switch try await product.purchase() {
            case .success(let verification):
                if case .verified(let transaction) = verification {
                    await refreshEntitlement()
                    await transaction.finish()
                } else {
                    errorMessage = "The purchase could not be verified. Please try restoring purchases."
                }
            case .pending:
                errorMessage = "Your purchase is pending approval. Access will unlock when Apple confirms it."
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            errorMessage = "The purchase could not be completed: \(error.localizedDescription)"
        }
    }

    func restore() async {
        guard !isBusy else { return }
        errorMessage = nil
        isBusy = true
        defer { isBusy = false }
        do {
            try await syncAppStore()
            await refreshEntitlement()
            if !hasFullAccess {
                errorMessage = "No full-access purchase was found for this Apple Account."
            }
        } catch {
            errorMessage = "Could not restore purchases: \(error.localizedDescription)"
        }
    }
}
