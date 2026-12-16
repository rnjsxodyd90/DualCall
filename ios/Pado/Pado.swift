#if DEBUG && targetEnvironment(simulator)
import StoreKit
#endif
import SwiftUI
import UniformTypeIdentifiers

@main struct PadoApp: App {
    @StateObject private var phone = Phone()
    @StateObject private var store = Store()
    @Environment(\.scenePhase) private var phase
    private var billingUser: UUID? { phone.account?.billingEnabled == true ? phone.account?.userId : nil }
    #if DEBUG && targetEnvironment(simulator)
    @StateObject private var billing = Billing()
    #endif
    var body: some Scene {
        WindowGroup {
            Home().tint(.primary).environment(\.locale, phone.language.locale)
                .environmentObject(phone).environmentObject(store)
                .task(id: phase) { if phase == .active { await phone.resume() } }
                .task(id: phone.account?.userId) { await phone.monitor() }
                .task(id: billingUser) { if let billingUser { await store.updates(phone, user: billingUser) } }
                .task(id: billingUser) { if let billingUser { await store.unfinished(phone, user: billingUser) } }
                #if DEBUG && targetEnvironment(simulator)
                .environmentObject(billing)
                .task { if phone.origin == nil { await billing.load() } }
                .task {
                    guard phone.origin == nil, billing.allowed else { return }
                    for await result in Transaction.updates { await billing.accept(result) }
                }
                #endif
        }
    }
}

private struct LanguagePicker: View {
    let title: String
    @Binding var selection: PadoLanguage

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(PadoLanguage.allCases, id: \.self) { language in
                Text(verbatim: language.name).tag(language)
            }
        }.pickerStyle(.menu)
    }
}

struct Home: View {
    @EnvironmentObject private var phone: Phone
    #if DEBUG && targetEnvironment(simulator)
    @EnvironmentObject var billing: Billing
    #endif
    var body: some View {
        let ui = phone.language
        NavigationStack {
            List {
                Section {
                    LanguagePicker(title: ui.text("language.app"), selection: Binding(
                        get: { phone.language }, set: phone.changeLanguage
                    )).disabled(phone.busy)
                }
                if phone.origin != nil {
                    Section {
                        NavigationLink { RequestForm(kind: .general) } label: {
                            row("phone", ui.text("general"), ui.text("general.detail"))
                        }
                    }
                    PhoneSection()
                }
                #if DEBUG && targetEnvironment(simulator)
                if phone.origin == nil {
                    Section {
                        NavigationLink { PlansView() } label: {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(ui.text("test.allowance", ui.text(billing.current?.title ?? "plan.first"))).font(.subheadline).foregroundStyle(.secondary)
                                Text(ui.text("minutes", billing.included + billing.extra)).font(.largeTitle.monospacedDigit())
                                HStack(spacing: 3) {
                                    ForEach(0..<billing.included, id: \.self) { _ in
                                        Capsule().fill(Color(red: 0.11, green: 0.37, blue: 0.75)).frame(height: 7)
                                    }
                                }.accessibilityHidden(true)
                                Text(ui.text("test.breakdown", billing.included, billing.extra)).font(.footnote)
                            }.padding(.vertical, 8)
                        }
                    }
                }
                #endif
                Section(ui.text("home.actions")) {
                    NavigationLink { RequestForm(kind: .book) } label: { row("fork.knife", ui.text("book"), ui.text("book.detail")) }
                    NavigationLink { Shopping() } label: { row("magnifyingglass", ui.text("shop"), ui.text("shop.detail")) }
                    NavigationLink { RequestForm(kind: .refund) } label: { row("arrow.uturn.backward", ui.text("refund"), ui.text("refund.detail")) }
                }
                Section(ui.text("home.usage")) {
                    Text(phone.origin == nil ? ui.text("home.offline") : ui.text("home.online")).font(.subheadline)
                    NavigationLink(ui.text("privacy")) { PrivacyView() }
                }
            }.navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .principal) { Label(ui.text("brand"), systemImage: "water.waves").labelStyle(.titleAndIcon).font(.headline) } }
        }
    }
    func row(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) { Text(title).font(.headline); Text(detail).font(.subheadline).foregroundStyle(.secondary) }
        }.padding(.vertical, 8)
    }
}

private struct CountryList: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var phone: Phone
    @Binding var selection: String
    private final class Search: ObservableObject { @Published var text = "" }
    @StateObject private var query = Search()

    var body: some View {
        let ui = phone.language
        let matches = DialRegion.choices(query.text, ui: ui, online: phone.origin != nil)
        List {
            if matches.contains("NL") { Section { row("NL", ui) } }
            let europe = matches.filter { $0 != "NL" && $0 != "KR" }
            if !europe.isEmpty {
                Section(ui.text("country.europe")) {
                    ForEach(europe, id: \.self) { code in row(code, ui) }
                }
            }
            if matches.contains("KR") { Section { row("KR", ui) } }
        }
        .overlay { if matches.isEmpty { ContentUnavailableView.search(text: query.text) } }
        .searchable(text: $query.text, placement: .navigationBarDrawer(displayMode: .always), prompt: ui.text("country.search"))
        .navigationTitle(ui.text("country")).navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ code: String, _ ui: PadoLanguage) -> some View {
        Button {
            selection = code
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Text(verbatim: DialRegion.name(code, ui)).multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Text(verbatim: DialRegion.all[code]?.prefix ?? "").monospacedDigit().foregroundStyle(.secondary).fixedSize()
                Image(systemName: "checkmark").opacity(selection == code ? 1 : 0).accessibilityHidden(true)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.accessibilityAddTraits(selection == code ? .isSelected : [])
    }
}

@MainActor final class RequestFormDraft: ObservableObject {
    @Published var mode = "NL"
    @Published var language: PadoLanguage = .en
    @Published var number = ""
    @Published var goal = ""
    @Published var automatic = false
    @Published var party = 2
    @Published var name = ""
    @Published var date = Date().addingTimeInterval(86400)
    @Published var order = ""
    @Published var reason = "damaged"
    var requestID = UUID()
    var lastRequest: [String: String]?
    @Published var createdID: String?
    @Published var export: RequestDocument?
    @Published var saving = false
    @Published var status = ""
}

struct RequestForm: View {
    @EnvironmentObject private var phone: Phone
    enum Kind: String { case general, book, refund }
    let kind: Kind
    @StateObject private var draft = RequestFormDraft()
    var region: DialRegion? { DialRegion.all[draft.mode] }
    var zone: TimeZone { TimeZone(identifier: region?.zone ?? "Europe/Amsterdam") ?? .current }
    var clean: String { region?.international(draft.number) ?? "" }
    var legacy: Bool { draft.mode == "NL" || draft.mode == "KR" }
    var goal: String { Call.normalizeGoal(draft.goal) }
    var valid: Bool {
        guard !clean.isEmpty else { return false }
        if kind == .general { return phone.origin != nil && Call.validGoal(goal) }
        if kind == .book { return draft.date > Date() && draft.name.range(of: #"^\p{L}[\p{L} '-]{0,39}$"#, options: .regularExpression) != nil }
        return draft.order.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9-]{2,31}$"#, options: .regularExpression) != nil
    }
    func fields() -> [String: String] {
        var fields = ["version":"1", "mode":draft.mode, "number":clean, "kind":kind.rawValue, "language":draft.language.rawValue]
        switch kind {
        case .general:
            fields["goal"] = goal
            if draft.automatic { fields["conversation"] = "auto" }
        case .book:
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = "yyyy-MM-dd"
            fields["date"] = f.string(from: draft.date); f.dateFormat = "HH:mm"
            fields["time"] = f.string(from: draft.date)
            fields["party"] = String(draft.party)
            fields["name"] = draft.name
        case .refund:
            fields["order"] = draft.order
            fields["reason"] = draft.reason
        }
        return fields
    }
    var body: some View {
        let ui = phone.language
        Form {
            Section(ui.text("destination")) {
                NavigationLink {
                    CountryList(selection: $draft.mode)
                } label: {
                    LabeledContent(ui.text("country")) {
                        Text(verbatim: DialRegion.name(draft.mode, ui) + "  " + (region?.prefix ?? "")).monospacedDigit()
                    }.frame(minHeight: 44)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(ui.text("number")).font(.subheadline)
                    TextField(ui.text("country.input"), text: $draft.number).keyboardType(.phonePad)
                        .textContentType(.telephoneNumber).accessibilityLabel(ui.text("number"))
                    if !draft.number.isEmpty {
                        Text(verbatim: clean.isEmpty ? ui.text("country.invalid", region?.prefix ?? "") : clean)
                            .monospacedDigit().font(.footnote).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 4)
                if phone.origin != nil { LanguagePicker(title: ui.text("language.call"), selection: $draft.language) }
                if let account = phone.account, !account.dials(draft.mode) {
                    Text(ui.text("country.draft")).font(.footnote).foregroundStyle(.secondary)
                }
            }
            switch kind {
            case .general:
                Section(ui.text("general.goal")) {
                    TextField(ui.text("general.example"), text: $draft.goal, axis: .vertical)
                        .lineLimit(3...).accessibilityLabel(ui.text("general.goal"))
                    if !Call.validGoal(goal) { Text(ui.text("general.invalid")).font(.footnote) }
                    Text(ui.text("general.sensitive")).font(.footnote)
                }
            case .book:
                Section(ui.text("country.time", zone.identifier.replacingOccurrences(of: "_", with: " "))) {
                    DatePicker(ui.text("datetime"), selection: $draft.date, in: Date()...).environment(\.timeZone, zone)
                    Stepper(ui.text("party", draft.party), value: $draft.party, in: 1...20)
                    TextField(ui.text("name"), text: $draft.name)
                }
            case .refund:
                Section(ui.text("order")) {
                    TextField(ui.text("order.number"), text: $draft.order).autocorrectionDisabled().textInputAutocapitalization(.never)
                    Picker(ui.text("reason"), selection: $draft.reason) {
                        Text(ui.text("reason.damaged")).tag("damaged"); Text(ui.text("reason.missing")).tag("missing")
                        Text(ui.text("reason.wrong")).tag("wrong"); Text(ui.text("reason.returned")).tag("returned")
                    }
                    Text(ui.text("order.warning")).font(.footnote)
                }
            }
            Section(ui.text("scope")) {
                if kind == .general {
                    Toggle(ui.text("auto.title"), isOn: $draft.automatic).font(.body)
                    ConversationScope(automatic: draft.automatic)
                } else {
                    Text(ui.text(kind == .book ? "scope.book" : "scope.refund"))
                }
            }.font(.subheadline)
            if phone.origin != nil {
                Section(ui.text("request.iphone")) {
                    if let account = phone.account {
                        Text(ui.text(Disclosure.storage)).font(.subheadline)
                        let canDial = account.canDial(clean, mode: draft.mode)
                        if let commerce = account.commerce {
                            Group {
                                if commerce.supported { Destinations(commerce: commerce) }
                                if !clean.isEmpty && commerce.allowedNumbers?.contains(clean) == false {
                                    Text(ui.text("limits.unlisted"))
                                }
                            }.font(.subheadline)
                        }
                        Text(ui.text(canDial ? "request.deadline" : "request.saveOnly")).font(.subheadline)
                        Button(ui.text(canDial ? "request.send" : "request.save")) {
                            let request = fields()
                            if request != draft.lastRequest { draft.requestID = UUID(); draft.lastRequest = request }
                            let id = draft.requestID
                            Task {
                                let created = await phone.create(request, id: id)
                                if fields() == request { draft.createdID = created }
                            }
                        }.disabled(!valid || phone.busy || phone.needsTranslation)
                        if phone.busy { ProgressView(ui.text("request.check")) }
                        if !phone.callError.isEmpty { Text(ui.text(phone.callError)) }
                    } else { NavigationLink(ui.text("account.start")) { AccountView() } }
                }
            }
            if kind != .general && legacy {
                Section(ui.text("mac")) {
                    Text(ui.text(phone.origin == nil ? "language.macLocal" : "language.mac"))
                    Text(ui.text("mac.warning")).foregroundStyle(.secondary)
                    Button(ui.text("mac.save")) {
                        // The Mac importer derives language from the country.
                        let request = fields().filter { $0.key != "language" }
                        do { draft.export = RequestDocument(data: try JSONEncoder().encode(request)); draft.saving = true } catch { draft.status = "mac.createError" }
                    }.disabled(!valid)
                    if !valid { Text(ui.text("request.invalid")).foregroundStyle(.secondary) }
                    if !draft.status.isEmpty { Text(ui.text(draft.status)) }
                }.font(.subheadline)
            }
        }.navigationTitle(ui.text(kind.rawValue)).navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $draft.createdID) { CallView(id: $0) }
        .fileExporter(isPresented: $draft.saving, document: draft.export, contentType: .json, defaultFilename: "Pado-\(draft.mode)") { result in
            switch result { case .success: draft.status = "mac.saved"
            case .failure: draft.status = "mac.saveError" }
        }.onChange(of: draft.mode) { draft.number = ""; draft.status = ""; draft.createdID = nil }
    }
}

struct RequestDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { guard let d = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }; data = d }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

@MainActor final class ShoppingDraft: ObservableObject {
    @Published var term = ""
    @Published var store = "BOL"
}

struct Shopping: View {
    @EnvironmentObject private var phone: Phone
    @StateObject private var draft = ShoppingDraft()
    var url: URL? {
        let text = draft.term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.range(of: #"^[\p{L}\p{N}][\p{L}\p{M}\p{N} .+-]{0,79}$"#, options: .regularExpression) != nil,
              text.range(of: #"(?:\d[ .-]*){7}"#, options: .regularExpression) == nil,
              let q = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return URL(string: draft.store == "BOL" ? "https://www.bol.com/nl/nl/s/?searchtext=\(q)" : "https://www.apple.com/\(draft.store)/search/\(q)?src=aos&tab=accessories")
    }
    var body: some View {
        let ui = phone.language
        Form {
            Section(ui.text("shop.where")) {
                Picker(ui.text("shop.store"), selection: $draft.store) { Text("bol.com").tag("BOL"); Text("Apple NL").tag("nl"); Text("Apple KR").tag("kr") }.pickerStyle(.segmented)
                TextField(ui.text("shop.term"), text: $draft.term).autocorrectionDisabled()
            }
            Section {
                Text(ui.text("shop.notice"))
                if let url { Link(ui.text("shop.open"), destination: url) }
            }
        }.navigationTitle(ui.text("shop"))
    }
}

struct ConversationScope: View {
    @EnvironmentObject private var phone: Phone
    let automatic: Bool

    var body: some View {
        let ui = phone.language
        if automatic {
            Text(ui.text("auto.scope"))
            Text(ui.text("auto.limits"))
            Text(ui.text("auto.storage"))
        } else {
            Text(ui.text("general.review"))
        }
        Text(ui.text("general.local"))
        Text(ui.text("general.consent"))
    }
}

enum Disclosure {
    static let storage = "privacy.storage"
    static let voice = "privacy.voice"
    static let deletion = "privacy.delete"
}

struct PrivacyView: View {
    @EnvironmentObject private var phone: Phone
    var body: some View {
        let ui = phone.language
        List {
            if phone.origin != nil {
                Section(ui.text("privacy.iphone")) {
                    Text(ui.text("privacy.data"))
                    Text(ui.text("auto.storage"))
                    Text(ui.text("rehearse.notice"))
                    Text(ui.text("general.local"))
                    Text(ui.text("general.consent"))
                    Text(ui.text(Disclosure.storage))
                    Text(ui.text(Disclosure.voice))
                    Text(ui.text(Disclosure.deletion))
                }
            } else {
                Section(ui.text("privacy.localTitle")) { Text(ui.text("privacy.local")) }
            }
            Section(ui.text("mac")) { Text(ui.text("privacy.mac")) }
            Section(ui.text("privacy.shopping")) { Text(ui.text("privacy.results")) }
            Section(ui.text("privacy.macApproval")) { Text(ui.text("privacy.macVoice")) }
            Section(ui.text("privacy.macDuring")) { Text(ui.text("privacy.macConsent")) }
            Section {
                LegalLinks()
                Link(ui.text("support"), destination: URL(string: "https://rnjsxodyd90.github.io/DualCall/")!)
            }
        }.navigationTitle(ui.text("privacy")).navigationBarTitleDisplayMode(.inline)
    }
}
