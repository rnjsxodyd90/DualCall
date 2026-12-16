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
                        Offer(id: "dualcall.pro.monthly", title: "plan.pro", minutes: 25, example: "€24.99"),
                        Offer(id: "dualcall.max.monthly", title: "plan.max", minutes: 50, example: "€49.99"),
                        Offer(id: "dualcall.ultra.monthly", title: "plan.ultra", minutes: 100, example: "€99.99"),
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
    var extra: Int { packs * (Offer.plans.first { !$0.monthly }?.minutes ?? 0) }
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
    private var loadedFor: UUID?

    private func matches(_ value: AppStore.Environment, _ account: Account?) -> Bool {
        guard let account, account.billingEnabled else { return false }
        return (value == .production && account.billingEnvironment == "Production") ||
            (value == .sandbox && account.billingEnvironment == "Sandbox")
    }
    func load(_ phone: Phone) async {
        guard let me = phone.account, me.billingEnabled, !busy else { return }
        busy = true; defer { busy = false }
        products = []; message = ""; environment = nil; loadedFor = nil
        guard me.canBuy else { return }
        do {
            guard case .verified(let app) = try await AppTransaction.shared,
                  CaptureStore.map(app.environment) == .production || CaptureStore.map(app.environment) == .sandbox else {
                message = "store.local"; return
            }
            guard phone.account?.userId == me.userId, phone.account?.billingEnabled == true else { return }
            guard matches(CaptureStore.map(app.environment), phone.account) else {
                message = "store.mismatch"; return
            }
            let items = try await Product.products(for: Offer.plans.map(\.id))
            guard !Task.isCancelled, phone.account?.userId == me.userId, phone.account?.canBuy == true,
                  matches(CaptureStore.map(app.environment), phone.account) else { return }
            environment = CaptureStore.map(app.environment); loadedFor = me.userId
            products = items.filter { product in
                guard let offer = Offer.plans.first(where: { $0.id == product.id }) else { return false }
                if !offer.monthly { return product.type == .consumable }
                guard product.type == .autoRenewable, let period = product.subscription?.subscriptionPeriod else { return false }
                return period.unit == .month && period.value == 1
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
            try await phone.redeem(result.jwsRepresentation, user: user, sandbox: tx.environment == .sandbox)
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
    func buy(_ product: Product, for me: Account, phone: Phone) async {
        guard phone.account?.userId == me.userId, me.canBuy, loadedFor == me.userId, !busy, !phone.busy,
              !awaitingDelivery(me.userId), let environment, matches(environment, me),
              products.contains(where: { $0.id == product.id }) else { return }
        busy = true; defer { busy = false }; message = ""
        do {
            // The account or approved recipients may have changed since the user saw this offer.
            guard (try? await phone.refreshBalance()) == true, !Task.isCancelled,
                  let current = phone.account, current.userId == me.userId,
                  current.canBuy, matches(environment, current), current.commerce == me.commerce,
                  !awaitingDelivery(me.userId), !phone.busy else { message = "store.recheck"; return }
            switch try await product.purchase(options: [.appAccountToken(me.userId)]) {
            case .success(let result):
                guard case .verified(let tx) = result, tx.productID == product.id,
                      tx.appAccountToken == me.userId, tx.environment == environment else {
                    message = "store.unverified"; return
                }
                if !(await deliver(result, to: phone, user: me.userId)), message.isEmpty { message = "store.unverified" }
            case .userCancelled: message = "purchase.cancelled"
            case .pending: message = "purchase.pending"
            @unknown default: message = "purchase.unknown"
            }
        } catch { message = "store.unknown" }
    }
    func restore(_ phone: Phone) async {
        guard let me = phone.account, me.billingEnabled, !busy else { return }
        busy = true; defer { busy = false }; message = ""
        do {
            try await AppStore.sync()
            await unfinished(phone, user: me.userId)
            for await entry in StoreKit.Transaction.currentEntitlements {
                guard case .verified(let tx) = entry else { message = "store.unverified"; continue }
                guard matches(tx.environment, phone.account), tx.productType == .autoRenewable else { continue }
                await deliver(entry, to: phone, user: me.userId)
            }
            if message.isEmpty && !awaitingDelivery(me.userId) { message = "store.nothing" }
            await phone.resume()
        } catch { message = "store.restoreError" }
    }
}

struct StoreSection: View {
    let me: Account
    @EnvironmentObject private var phone: Phone
    @EnvironmentObject private var store: Store
    var body: some View {
        let ui = phone.language
        Section(ui.text(me.billingEnvironment == "Sandbox" ? "store.sandbox" : "store.title")) {
            if me.billingEnvironment == "Sandbox" { Text(ui.text("store.sandboxNotice")).font(.subheadline) }
            if let balance = me.testBalance {
                LabeledContent(ui.text("balance.included"), value: ui.text("minutes", balance.includedMinutes))
                LabeledContent(ui.text("balance.extra"), value: ui.text("minutes", balance.packMinutes))
            }
            if store.awaitingDelivery(me.userId) {
                Text(ui.text("store.unfinished"))
            }
            if me.canBuy {
                Text(ui.text("store.offers")).font(.subheadline)
                if let limits = me.commerce {
                    Text(ui.text("store.meter")).font(.footnote)
                    if limits.validLimits {
                        Text(ui.text("store.daily", limits.maxCallMinutes, limits.dailyMinutes, limits.dailyCalls)).font(.footnote).monospacedDigit()
                    }
                }
                ForEach(Offer.plans) { offer in
                    if let product = store.products.first(where: { $0.id == offer.id }) {
                        Button { Task { await store.buy(product, for: me, phone: phone) } } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                LabeledContent(ui.text(offer.monthly ? "store.subscribe" : "store.buy", ui.text(offer.title)),
                                               value: product.displayPrice + (offer.monthly ? ui.text("price.month") : ui.text("price.once")))
                                    .font(.headline).monospacedDigit()
                                Text(offer.monthly ? ui.text("plan.week", offer.minutes) : ui.text("plan.once"))
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }.padding(.vertical, 4)
                        }.disabled(store.awaitingDelivery(me.userId))
                    }
                }
                Text(ui.text("store.reset")).font(.footnote)
                Text(ui.text("store.renewal")).font(.footnote)
            } else {
                Text(ui.text("store.paused")).font(.subheadline)
            }
            if store.busy { ProgressView(ui.text("store.checking")) }
            if !store.message.isEmpty { Text(ui.text(store.message)).font(.subheadline) }
            if me.canBuy && store.products.isEmpty && !store.busy { Button(ui.text("store.reload")) { Task { await store.load(phone) } } }
            Button(ui.text("store.restore")) { Task { await store.restore(phone) } }
            Text(ui.text("store.restoreInfo")).font(.footnote)
            if me.testBalance == nil {
                Link(ui.text("store.manage"), destination: URL(string: "https://apps.apple.com/account/subscriptions")!)
            }
            LegalLinks()
        }.disabled(store.busy).task(id: me.canBuy ? me.userId : nil) { await store.load(phone) }
    }
}


// CAPTURE BRANCH ONLY. Not in the App Store build.
// StoreKit Testing reports the environment `.xcode`. In a simulator, treat it as Sandbox or Production so the real store section can render with local products.
enum CaptureStore {
    #if targetEnvironment(simulator)
    static var stand: AppStore.Environment = .sandbox
    #endif
    static func map(_ value: AppStore.Environment) -> AppStore.Environment {
        #if targetEnvironment(simulator)
        return value == .xcode ? stand : value
        #else
        return value
        #endif
    }
}
