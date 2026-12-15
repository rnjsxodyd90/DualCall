import SwiftUI
import StoreKit

struct Offer: Identifiable {
    let id: String
    let title: String
    let minutes: Int
    let example: String
    var monthly: Bool { id.hasSuffix(".monthly") }
    #if DEBUG && targetEnvironment(simulator)
    func examplePrice(in locale: Locale) -> String {
        guard let amount = Decimal(string: String(example.dropFirst()), locale: Locale(identifier: "en_US_POSIX")) else { return example }
        return amount.formatted(.currency(code: "EUR").locale(locale))
    }
    #endif
    static let plans = [Offer(id: "dualcall.plus.monthly", title: "plan.plus", minutes: 10, example: "€9.99"),
                        Offer(id: "dualcall.pro.monthly", title: "plan.pro", minutes: 25, example: "€19.99"),
                        Offer(id: "dualcall.extra5", title: "plan.extra", minutes: 5, example: "€2.99")]
}

#if DEBUG && targetEnvironment(simulator)
// A development storefront only. Never grant a live entitlement from client state.
@MainActor final class Billing: ObservableObject {
    @Published var products: [Product] = []
    @Published var status = ""
    @Published var busy = false
    @Published var current: Offer?
    @Published var packs = 0
    var included: Int { current?.minutes ?? 2 }
    var extra: Int { packs * Offer.plans[2].minutes }
    var allowed: Bool {
        #if DEBUG && targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }
    func load() async {
        guard allowed else { return }
        do {
            guard case .verified(let app) = try await AppTransaction.shared, app.environment == .xcode else {
                status = "test.local"; return
            }
            products = try await Product.products(for: Offer.plans.map(\.id))
            if products.isEmpty { status = "test.config" }
            await refresh()
        } catch { status = "test.loadError" }
    }
    func refresh() async {
        guard allowed else { return }
        var best: Offer?
        for await entry in Transaction.currentEntitlements {
            guard case .verified(let tx) = entry, tx.environment == .xcode, tx.revocationDate == nil,
                  !tx.isUpgraded, let end = tx.expirationDate, end > Date(),
                  let offer = Offer.plans.first(where: { $0.id == tx.productID && $0.monthly }) else { continue }
            if offer.minutes > (best?.minutes ?? 0) { best = offer }
        }
        current = best
        packs = UserDefaults.standard.stringArray(forKey: "testPacks")?.count ?? 0
    }
    func accept(_ result: VerificationResult<StoreKit.Transaction>) async {
        guard allowed, case .verified(let tx) = result, tx.environment == .xcode,
              let offer = Offer.plans.first(where: { $0.id == tx.productID }) else {
            status = "test.verified"; return
        }
        if !offer.monthly {
            var ids = Set(UserDefaults.standard.stringArray(forKey: "testPacks") ?? [])
            if tx.revocationDate == nil { ids.insert(String(tx.id)) } else { ids.remove(String(tx.id)) }
            UserDefaults.standard.set(Array(ids), forKey: "testPacks")
        }
        await tx.finish()
        await refresh()
        status = "test.success"
    }
    func purchase(_ product: Product) async {
        guard allowed, products.contains(where: { $0.id == product.id }), !busy else { return }
        busy = true; defer { busy = false }
        do {
            switch try await product.purchase() {
            case .success(let result): await accept(result)
            case .userCancelled: status = "purchase.cancelled"
            case .pending: status = "purchase.pending"
            @unknown default: status = "purchase.unknown"
            }
        } catch { status = "test.failed" }
    }
    func restore() async {
        guard allowed, !products.isEmpty, !busy else { return }
        busy = true; defer { busy = false }
        do { try await AppStore.sync(); await refresh(); status = "test.restoreSuccess" }
        catch { status = "test.restoreError" }
    }
}

struct PlansView: View {
    @EnvironmentObject private var phone: Phone
    @EnvironmentObject var billing: Billing
    var body: some View {
        let ui = phone.language
        List {
            Section(ui.text("plan.first")) { Text(ui.text("test.free")) }
            Section(ui.text("test.prices")) {
                ForEach(Offer.plans) { offer in
                    let product = billing.products.first { $0.id == offer.id }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(ui.text(offer.title)).font(.headline)
                            Spacer()
                            Text((product?.displayPrice ?? offer.examplePrice(in: ui.locale)) + (offer.monthly ? ui.text("price.month") : ui.text("price.once"))).monospacedDigit()
                        }
                        Text(offer.monthly ? ui.text("plan.week", offer.minutes) : ui.text("plan.noExpiry", offer.minutes)).foregroundStyle(.secondary)
                        if let product { Button(ui.text("test.buy")) { Task { await billing.purchase(product) } }.disabled(billing.busy) }
                    }.padding(.vertical, 6)
                }
            }
            Section(ui.text("test.rules")) {
                Text(ui.text("test.reset"))
                Text(ui.text("test.rounding"))
                Text(ui.text("test.noSales"))
            }.font(.subheadline)
            if billing.allowed {
                Section { Button(ui.text("test.restore")) { Task { await billing.restore() } }.disabled(billing.products.isEmpty || billing.busy)
                    if !billing.status.isEmpty { Text(ui.text(billing.status)).font(.footnote) }
                }
            }
        }.navigationTitle(ui.text("prices")).navigationBarTitleDisplayMode(.inline)
    }
}
#endif

@MainActor final class Store: ObservableObject {
    @Published private(set) var products: [Product] = []
    @Published private(set) var message = ""
    @Published private(set) var busy = false
    private var processing = Set<UInt64>()
    @Published private var undelivered: [UInt64: UUID] = [:]
    func awaitingDelivery(_ user: UUID) -> Bool { undelivered.values.contains(user) }
    private var environment: AppStore.Environment?

    private func matches(_ value: AppStore.Environment, _ account: Account?) -> Bool {
        guard let account, account.billingEnabled else { return false }
        return (value == .production && account.billingEnvironment == "Production") ||
            (value == .sandbox && account.billingEnvironment == "Sandbox")
    }
    func load(_ phone: Phone) async {
        guard let me = phone.account, me.billingEnabled, !busy else { return }
        busy = true; defer { busy = false }
        products = []; message = ""; environment = nil
        do {
            guard case .verified(let app) = try await AppTransaction.shared,
                  app.environment == .production || app.environment == .sandbox else {
                message = "store.local"; return
            }
            guard phone.account?.userId == me.userId, phone.account?.billingEnabled == true else { return }
            guard matches(app.environment, phone.account) else {
                message = "store.mismatch"; return
            }
            environment = app.environment
            let items = try await Product.products(for: Offer.plans.map(\.id))
            guard phone.account?.userId == me.userId, phone.account?.billingEnabled == true else { return }
            products = items.filter { product in
                guard let offer = Offer.plans.first(where: { $0.id == product.id }) else { return false }
                return product.type == (offer.monthly ? .autoRenewable : .consumable)
            }
            if products.isEmpty { message = "store.productsError" }
        } catch { message = "store.connection" }
    }

    // Only the server grants minutes. Leave undelivered transactions unfinished for recovery.
    @discardableResult private func deliver(_ result: VerificationResult<StoreKit.Transaction>,
                                          to phone: Phone, user: UUID) async -> Bool {
        guard phone.account?.billingEnabled == true, phone.account?.userId == user,
              case .verified(let tx) = result, tx.appAccountToken == user,
              matches(tx.environment, phone.account),
              Offer.plans.contains(where: { $0.id == tx.productID }),
              tx.appBundleID == Bundle.main.bundleIdentifier,
              processing.insert(tx.id).inserted else { return false }
        defer { processing.remove(tx.id) }
        undelivered[tx.id] = user
        do {
            try await phone.redeem(result.jwsRepresentation, user: user)
            await tx.finish()
            undelivered.removeValue(forKey: tx.id)
            if phone.account?.userId == user, !awaitingDelivery(user) { message = "store.verified" }
            return true
        } catch {
            if phone.account?.userId == user { message = PhoneError.describe(error) }
            return false
        }
    }
    func updates(_ phone: Phone, user: UUID) async {
        for await entry in StoreKit.Transaction.updates {
            guard !Task.isCancelled else { return }
            await deliver(entry, to: phone, user: user)
        }
    }
    func unfinished(_ phone: Phone, user: UUID) async {
        for await entry in StoreKit.Transaction.unfinished {
            guard !Task.isCancelled else { return }
            await deliver(entry, to: phone, user: user)
        }
    }
    func buy(_ product: Product, phone: Phone) async {
        guard let me = phone.account, me.billingEnabled, !busy, !awaitingDelivery(me.userId), let environment, matches(environment, me),
              products.contains(where: { $0.id == product.id }) else { return }
        busy = true; defer { busy = false }; message = ""
        do {
            switch try await product.purchase(options: [.appAccountToken(me.userId)]) {
            case .success(let result):
                guard case .verified(let tx) = result, tx.productID == product.id,
                      tx.appAccountToken == me.userId, tx.environment == environment else {
                    message = "store.unverified"; return
                }
                await deliver(result, to: phone, user: me.userId)
            case .userCancelled: message = "purchase.cancelled"
            case .pending: message = "purchase.pending"
            @unknown default: message = "purchase.unknown"
            }
        } catch { message = "store.unknown" }
    }
    func restore(_ phone: Phone) async {
        guard let me = phone.account, me.billingEnabled, !busy, let environment else { return }
        busy = true; defer { busy = false }; message = ""
        do {
            try await AppStore.sync()
            await unfinished(phone, user: me.userId)
            for await entry in StoreKit.Transaction.currentEntitlements {
                guard case .verified(let tx) = entry, tx.environment == environment,
                      tx.productType == .autoRenewable else { continue }
                await deliver(entry, to: phone, user: me.userId)
            }
            if message.isEmpty && !awaitingDelivery(me.userId) { message = "store.nothing" }
            await phone.resume()
        } catch { message = "store.restoreError" }
    }
    var canRestore: Bool { environment != nil && !busy }
}

struct StoreSection: View {
    let me: Account
    @EnvironmentObject private var phone: Phone
    @EnvironmentObject private var store: Store
    var body: some View {
        let ui = phone.language
        Section(ui.text("store.buy")) {
            if store.awaitingDelivery(me.userId) {
                Text(ui.text("store.unfinished"))
            }
            ForEach(Offer.plans) { offer in
                if let product = store.products.first(where: { $0.id == offer.id }) {
                    Button { Task { await store.buy(product, phone: phone) } } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            LabeledContent(ui.text(offer.title), value: product.displayPrice + (offer.monthly ? ui.text("price.month") : ui.text("price.once")))
                            Text(offer.monthly ? ui.text("plan.week", offer.minutes) : ui.text("plan.once", offer.minutes))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }.padding(.vertical, 4)
                    }.disabled(store.awaitingDelivery(me.userId))
                }
            }
            Text(ui.text("store.reset")).font(.footnote)
            if store.busy { ProgressView(ui.text("store.checking")) }
            if !store.message.isEmpty { Text(ui.text(store.message)).font(.subheadline) }
            if store.products.isEmpty && !store.busy { Button(ui.text("store.reload")) { Task { await store.load(phone) } } }
            Button(ui.text("store.restore")) { Task { await store.restore(phone) } }.disabled(!store.canRestore)
            Text(ui.text("store.restoreInfo")).font(.footnote)
            Link(ui.text("store.manage"), destination: URL(string: "https://apps.apple.com/account/subscriptions")!)
            Link(ui.text("terms"), destination: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!)
            NavigationLink(ui.text("privacy")) { PrivacyView() }
        }.disabled(store.busy).task(id: me.userId) { await store.load(phone) }
    }
}
