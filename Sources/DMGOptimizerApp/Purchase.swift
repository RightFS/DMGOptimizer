import Combine
import Foundation
import StoreKit

/// The app's StoreKit entitlement and device-local free usage allowance.
/// UserDefaults is not a security boundary. This state does not unlock a separate CLI.
@available(macOS 13.0, *)
@MainActor
final class PurchaseManager: ObservableObject {
    static let freeOptimizationLimit = 5
    static let defaultProductID = "com.dmgoptimizer.unlimited"
    static let productIDInfoKey = "DMGOptimizerUnlimitedProductID"
    static let usageDefaultsKey = "DMGOptimizer.SuccessfulOptimizations"

    let productID: String
    @Published private(set) var successfulOptimizations: Int
    @Published private(set) var isEntitled = false
    @Published private(set) var isLoadingEntitlement = true
    @Published private(set) var isPurchasing = false
    @Published private(set) var isRestoring = false
    @Published private(set) var product: Product?
    @Published private(set) var statusMessage: String?

    var remainingFreeOptimizations: Int {
        max(0, Self.freeOptimizationLimit - successfulOptimizations)
    }

    var canOptimize: Bool {
        isEntitled || remainingFreeOptimizations > 0
    }

    private let defaults: UserDefaults
    private var updatesTask: Task<Void, Never>?
    private var startupTask: Task<Void, Never>?
    private var refreshGeneration = 0

    init(defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        self.defaults = defaults
        successfulOptimizations = max(0, defaults.integer(forKey: Self.usageDefaultsKey))
        let configured = (bundle.object(forInfoDictionaryKey: Self.productIDInfoKey) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        productID = configured.flatMap { $0.isEmpty ? nil : $0 } ?? Self.defaultProductID

        updatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                guard let self else { return }
                guard case .verified(let transaction) = result,
                      self.isUnlimitedTransaction(transaction) else { continue }
                await self.refreshEntitlements()
                await transaction.finish()
            }
        }
        startupTask = Task { [weak self] in
            await self?.refreshEntitlements()
            // Lookup failures are surfaced when the user actually tries to purchase.
            _ = try? await self?.loadProduct()
        }
    }

    deinit {
        updatesTask?.cancel()
        startupTask?.cancel()
    }

    /// Call exactly once after an optimization successfully writes its output.
    /// Failed and cancelled operations must not call this method.
    func recordSuccessfulOptimization() {
        // Re-read persisted state so two windows using the same defaults don't overwrite a count.
        let count = max(successfulOptimizations, defaults.integer(forKey: Self.usageDefaultsKey))
        successfulOptimizations = count < Int.max ? count + 1 : count
        defaults.set(successfulOptimizations, forKey: Self.usageDefaultsKey)
    }

    func refreshEntitlements() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        isLoadingEntitlement = true
        let entitled = await hasVerifiedUnlimitedPurchase()
        // Discard stale scans if a purchase/restore/update began a newer scan.
        if generation == refreshGeneration {
            isEntitled = entitled
            isLoadingEntitlement = false
        }
    }

    func hasVerifiedUnlimitedPurchase() async -> Bool {
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result, isUnlimitedTransaction(transaction),
               transaction.revocationDate == nil { return true }
        }
        return false
    }

    func purchase() async {
        guard !isPurchasing, !isRestoring, !isEntitled else { return }
        isPurchasing = true
        statusMessage = nil
        defer { isPurchasing = false }

        do {
            guard let product = try await loadProduct() else {
                statusMessage = "Unlimited optimizations are currently unavailable from the App Store."
                return
            }
            switch try await product.purchase() {
            case .success(let result):
                guard case .verified(let transaction) = result,
                      isUnlimitedTransaction(transaction) else {
                    statusMessage = "The App Store transaction could not be verified."
                    return
                }
                await refreshEntitlements()
                await transaction.finish()
                statusMessage = isEntitled ? "Unlimited optimizations unlocked."
                    : "No active unlimited purchase was found."
            case .pending:
                statusMessage = "Purchase is pending App Store approval."
            case .userCancelled:
                break
            @unknown default:
                statusMessage = "The App Store returned an unknown purchase result."
            }
        } catch is CancellationError {
            // The caller cancelled the action.
        } catch {
            statusMessage = "Purchase failed: \(error.localizedDescription)"
        }
    }

    func restorePurchases() async {
        guard !isRestoring, !isPurchasing else { return }
        isRestoring = true
        statusMessage = nil
        defer { isRestoring = false }
        do {
            try await AppStore.sync()
            await refreshEntitlements()
            statusMessage = isEntitled ? "Unlimited optimizations restored."
                : "No active unlimited purchase was found."
        } catch is CancellationError {
            // The caller cancelled the action.
        } catch {
            statusMessage = "Restore failed: \(error.localizedDescription)"
        }
    }

    private func isUnlimitedTransaction(_ transaction: Transaction) -> Bool {
        transaction.productID == productID && transaction.productType == .nonConsumable
    }

    @discardableResult
    private func loadProduct() async throws -> Product? {
        if let product { return product }
        let match = try await Product.products(for: [productID]).first {
            $0.id == productID && $0.type == .nonConsumable
        }
        if let match { product = match }
        return match
    }
}
