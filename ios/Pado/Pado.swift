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
                if phone.origin != nil { PhoneSection() }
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
                    NavigationLink { RequestForm(booking: true) } label: { row("fork.knife", ui.text("book"), ui.text("book.detail")) }
                    NavigationLink { Shopping() } label: { row("magnifyingglass", ui.text("shop"), ui.text("shop.detail")) }
                    NavigationLink { RequestForm(booking: false) } label: { row("arrow.uturn.backward", ui.text("refund"), ui.text("refund.detail")) }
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

@MainActor final class RequestFormDraft: ObservableObject {
    @Published var mode = "NL"
    @Published var language: PadoLanguage = .en
    @Published var number = ""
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
    let booking: Bool
    @StateObject private var draft = RequestFormDraft()
    var zone: TimeZone { TimeZone(identifier: draft.mode == "NL" ? "Europe/Amsterdam" : "Asia/Seoul")! }
    var clean: String { draft.number.filter { !" -()".contains($0) } }
    var valid: Bool {
        let pattern = draft.mode == "NL" ? #"^(?:0|\+31)[1-7][0-9]{8}$"# : #"^(?:0|\+82)(?:10[0-9]{8}|(?:2|3[1-3]|4[1-4]|5[1-5]|6[1-4])[0-9]{7,8})$"#
        guard clean.range(of: pattern, options: .regularExpression) != nil else { return false }
        if booking { return draft.date > Date() && draft.name.range(of: #"^\p{L}[\p{L} '-]{0,39}$"#, options: .regularExpression) != nil }
        return draft.order.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9-]{2,31}$"#, options: .regularExpression) != nil
    }
    func fields(forMac: Bool = false) -> [String: String] {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = "yyyy-MM-dd"
        let day = f.string(from: draft.date); f.dateFormat = "HH:mm"
        var fields = ["version":"1", "mode":draft.mode, "number":clean, "kind":booking ? "book":"refund"]
        fields.merge(booking ? ["date":day,"time":f.string(from: draft.date),"party":String(draft.party),"name":draft.name] : ["order":draft.order,"reason":draft.reason]) { a, _ in a }
        // The legacy Mac importer chooses speech from the country and rejects extra fields.
        if !forMac { fields["language"] = draft.language.rawValue }
        return fields
    }
    var body: some View {
        let ui = phone.language
        Form {
            Section(ui.text("destination")) {
                Picker(ui.text("country"), selection: $draft.mode) { Text(ui.text("country.nl")).tag("NL"); Text(ui.text("country.kr")).tag("KR") }.pickerStyle(.segmented)
                if phone.origin != nil { LanguagePicker(title: ui.text("language.call"), selection: $draft.language) }
                TextField(ui.text("number"), text: $draft.number).keyboardType(.phonePad)
            }
            if booking {
                Section(draft.mode == "NL" ? ui.text("time.amsterdam") : ui.text("time.seoul")) {
                    DatePicker(ui.text("datetime"), selection: $draft.date, in: Date()...).environment(\.timeZone, zone)
                    Stepper(ui.text("party", draft.party), value: $draft.party, in: 1...20)
                    TextField(ui.text("name"), text: $draft.name)
                }
            } else {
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
                Text(booking ? ui.text("scope.book") : ui.text("scope.refund"))
            }.font(.subheadline)
            if phone.origin != nil {
                Section(ui.text("request.iphone")) {
                    if let account = phone.account {
                        Text(ui.text(Disclosure.storage)).font(.subheadline)
                        Text(account.callsEnabled ? ui.text("request.deadline") : ui.text("request.saveOnly")).font(.subheadline)
                        Button(account.callsEnabled ? ui.text("request.send") : ui.text("request.save")) {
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
            Section(ui.text("mac")) {
                Text(ui.text(phone.origin == nil ? "language.macLocal" : "language.mac"))
                Text(ui.text("mac.warning")).foregroundStyle(.secondary)
                Button(ui.text("mac.save")) {
                    do { draft.export = RequestDocument(data: try JSONEncoder().encode(fields(forMac: true))); draft.saving = true } catch { draft.status = "mac.createError" }
                }.disabled(!valid)
                if !valid { Text(ui.text("request.invalid")).foregroundStyle(.secondary) }
                if !draft.status.isEmpty { Text(ui.text(draft.status)) }
            }.font(.subheadline)
        }.navigationTitle(booking ? ui.text("book") : ui.text("refund")).navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $draft.createdID) { CallView(id: $0) }
        .fileExporter(isPresented: $draft.saving, document: draft.export, contentType: .json, defaultFilename: "Pado-\(draft.mode)") { result in
            switch result { case .success: draft.status = "mac.saved"
            case .failure: draft.status = "mac.saveError" }
        }.onChange(of: draft.mode) { draft.number = ""; draft.status = "" }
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
                Link(ui.text("privacy.policy"), destination: URL(string: "https://rnjsxodyd90.github.io/DualCall/privacy.html")!)
                Link(ui.text("support"), destination: URL(string: "https://rnjsxodyd90.github.io/DualCall/")!)
            }
        }.navigationTitle(ui.text("privacy")).navigationBarTitleDisplayMode(.inline)
    }
}
