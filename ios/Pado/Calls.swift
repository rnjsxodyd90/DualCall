import SwiftUI

@MainActor private final class AccountForm: ObservableObject {
    @Published var username = ""
    @Published var password = ""
    @Published var deleting = false
    @Published var registrationAvailable: Bool?
    @Published var register = false {
        didSet { password = ""; acceptedTerms = false }
    }
    @Published var acceptedTerms = false
}

struct LegalLinks: View {
    @EnvironmentObject private var phone: Phone
    var body: some View {
        Link(phone.language.text("terms"), destination: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!)
        Link(phone.language.text("privacy.policy"), destination: URL(string: "https://rnjsxodyd90.github.io/DualCall/privacy.html")!)
    }
}

private struct SignInSection: View {
    @EnvironmentObject private var phone: Phone
    @ObservedObject var form: AccountForm

    var body: some View {
        let ui = phone.language
        let register = form.registrationAvailable == true && form.register
        Section {
            if form.registrationAvailable == true {
                Picker(ui.text("account"), selection: $form.register) {
                    Text(ui.text("account.login")).tag(false)
                    Text(ui.text("account.register")).tag(true)
                }.pickerStyle(.segmented)
            } else if form.registrationAvailable == nil {
                ProgressView(ui.text("account.checking"))
            } else if phone.error != "account.closed" {
                Text(ui.text("account.closed")).font(.footnote)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(ui.text("account.username")).font(.subheadline)
                TextField("", text: $form.username).accessibilityLabel(ui.text("account.username")).textContentType(.username)
                    .keyboardType(.asciiCapable).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(ui.text("account.password")).font(.subheadline)
                SecureField("", text: $form.password).accessibilityLabel(ui.text("account.password"))
                    .textContentType(register ? .newPassword : .password)
                if register { Text(ui.text("account.rules")).font(.footnote) }
            }
            if let origin = phone.origin {
                Text(ui.text("account.storage", origin.absoluteString)).font(.footnote)
                if origin.scheme == "http" { Text(ui.text("account.insecure")) }
            }
        }
        Section {
            if register {
                Text(ui.text("account.paid"))
                Text(ui.text("limits.scope"))
                Text(ui.text("account.permission"))
                Text(ui.text("auto.storage"))
                NavigationLink(ui.text("privacy")) { PrivacyView() }
                LegalLinks()
                Toggle(ui.text("account.agree"), isOn: $form.acceptedTerms)
            }
            Button(ui.text(register ? "account.register" : "account.login")) {
                let secret = form.password, username = form.username, accepted = form.acceptedTerms
                form.password = ""
                Task {
                    await phone.authenticate(username: username, password: secret, register: register, acceptedTerms: accepted)
                    if register && phone.error == "account.closed" {
                        form.register = false
                        form.registrationAvailable = false
                    }
                }
            }.disabled(!Phone.valid(form.username, form.password) || (register && !form.acceptedTerms))
        }.font(.subheadline)
    }
}

// Where paid calls can go. Shown before purchase and before the user sends a request.
struct Destinations: View {
    let commerce: Commerce
    @EnvironmentObject private var phone: Phone
    var body: some View {
        let ui = phone.language
        if commerce.allowedNumbers != nil {
            Text(ui.text("limits.scope"))
        } else {
            let names = commerce.regions.map { DialRegion.name($0, ui) }
                .sorted { $0.compare($1, options: .caseInsensitive, locale: ui.locale) == .orderedAscending }
            Text(ui.text("limits.open"))
            if names.count > 4 {
                DisclosureGroup(ui.text("limits.countries", names.count)) { Text(verbatim: names.joined(separator: "\n")) }
            } else { Text(verbatim: names.joined(separator: "\n")) }
            Text(ui.text("limits.language"))
        }
    }
}

private struct LimitsSection: View {
    let commerce: Commerce
    @EnvironmentObject private var phone: Phone
    var body: some View {
        let ui = phone.language
        Section(ui.text("limits.title")) {
            if commerce.supported { Destinations(commerce: commerce) }
            if commerce.validLimits {
                Text(ui.text("limits.usage", commerce.remainingToday, commerce.dailyMinutes, commerce.maxCallMinutes, commerce.dailyCalls))
                    .monospacedDigit()
            }
            if !commerce.supported { Text(ui.text("limits.ineligible")) }
            else if let numbers = commerce.allowedNumbers {
                VStack(alignment: .leading, spacing: 6) {
                    Text(ui.text("limits.recipients")).font(.headline)
                    Text(verbatim: numbers.joined(separator: "\n")).monospacedDigit().textSelection(.enabled).privacySensitive()
                }
            }
        }.font(.subheadline)
    }
}

struct AccountView: View {
    @EnvironmentObject private var phone: Phone
    @EnvironmentObject private var store: Store
    @StateObject private var form = AccountForm()
    var body: some View {
        let ui = phone.language
        Form {
            if !phone.error.isEmpty { Text(ui.text(phone.error)) }
            if let me = phone.account {
                Section(me.username) {
                    LabeledContent(ui.text("balance.included"), value: ui.text("minutes", me.includedMinutes))
                    LabeledContent(ui.text("balance.extra"), value: ui.text("minutes", me.packMinutes))
                    Button(ui.text("balance.refresh")) { Task { await phone.resume() } }
                }.monospacedDigit()
                if let commerce = me.commerce { LimitsSection(commerce: commerce) }
                if me.billingEnabled {
                    StoreSection(me: me)
                } else { Text(ui.text("account.noStore")) }
            } else if !phone.signedIn {
                SignInSection(form: form)
            } else {
                Button(ui.text("account.retry")) { Task { await phone.resume() } }
            }
            if phone.busy { ProgressView(ui.text("account.checking")) }
            if phone.signedIn {
                Section {
                    if phone.calls.contains(where: \.live) { Text(ui.text("account.stop")) }
                    Button(ui.text("account.logout")) { Task { await phone.signOut(delete: false) } }
                    if let me = phone.account {
                        Button(ui.text("account.delete"), role: .destructive) { form.deleting = true }
                            .alert(ui.text("account.confirm", me.username), isPresented: $form.deleting) {
                                Button(ui.text("delete"), role: .destructive) { Task { await phone.signOut(delete: true) } }
                                Button(ui.text("cancel"), role: .cancel) {}
                            } message: { Text(ui.text("account.irreversible") + " " + ui.text(Disclosure.deletion)) }
                    }
                }.disabled(store.busy || phone.calls.contains(where: \.live))
            }
        }.disabled(phone.busy).navigationTitle(ui.text("account.title")).navigationBarTitleDisplayMode(.inline)
        .task(id: phone.signedIn) {
            if phone.signedIn {
                form.register = false
                form.username = ""
                form.registrationAvailable = nil
                return
            }
            guard form.registrationAvailable == nil else { return }
            let enabled = await phone.registrationAvailable()
            if !Task.isCancelled { form.registrationAvailable = enabled }
        }
    }
}

struct PhoneSection: View {
    @EnvironmentObject private var phone: Phone
    var body: some View {
        let ui = phone.language
        Section {
            if let me = phone.account {
                ForEach(phone.calls.filter(\.live)) { call in
                    NavigationLink { CallView(id: call.id) } label: { CallRow(call: call) }
                }
                NavigationLink { AccountView() } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(ui.text("balance.remaining", me.username)).font(.subheadline)
                        Text(ui.text("minutes", me.includedMinutes + me.packMinutes)).font(.title.monospacedDigit())
                        Text(ui.text("balance.breakdown", me.includedMinutes, me.packMinutes)).font(.footnote).foregroundStyle(.secondary)
                    }.padding(.vertical, 6)
                }
                NavigationLink(ui.text("history.all")) { HistoryView() }
                if !me.callsEnabled { Text(ui.text("history.offline")).font(.footnote) }
            } else {
                NavigationLink(!phone.signedIn ? ui.text("account.start") : ui.text("account.check")) { AccountView() }
            }
            if !phone.error.isEmpty { Text(ui.text(phone.error)).font(.footnote) }
            if !phone.callError.isEmpty { Text(ui.text(phone.callError)).font(.footnote) }
        }
    }
}

private struct BriefView: View {
    @EnvironmentObject private var phone: Phone
    let brief: CallBrief
    var compact = false

    var body: some View {
        let ui = phone.language
        VStack(alignment: .leading, spacing: 6) {
            Text(ui.text(brief.reasonTitle)).font(.subheadline.bold())
            Text(ui.text("brief.counts", brief.automaticTurns, brief.ownerTurns))
                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            if let summary = brief.summary, !summary.isEmpty {
                Text(ui.text("brief.summary")).font(.footnote.bold())
                Text(verbatim: summary).lineLimit(compact ? 2 : nil)
            } else if compact, let answer = brief.answers.first {
                Text(ui.text("brief.excerpts")).font(.footnote.bold())
                if let question = brief.questions?.first, !question.isEmpty {
                    Text(verbatim: question).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(verbatim: answer).lineLimit(2)
            }
            if !compact {
                Text(ui.text("brief.excerpts")).font(.footnote.bold())
                if brief.answers.isEmpty { Text(ui.text("brief.none")) }
                ForEach(brief.answers.indices.prefix(3), id: \.self) { index in
                    if let questions = brief.questions, questions.indices.contains(index), !questions[index].isEmpty {
                        Text(verbatim: questions[index]).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Text(verbatim: brief.answers[index])
                }
                Text(ui.text("brief.warning")).font(.footnote).foregroundStyle(.secondary)
            }
        }.font(.subheadline)
    }
}

@MainActor private final class RehearsalState: ObservableObject {
    @Published var heard = "" { didSet { reset() } }
    @Published private(set) var result: Rehearsal?
    @Published private(set) var failure: String?
    @Published private(set) var pending: Task<Void, Never>?

    func reset() {
        pending?.cancel()
        pending = nil
        result = nil
        failure = nil
    }

    func run(_ phone: Phone, call: Call) {
        guard pending == nil else { return }
        let input = heard
        pending = Task { [self] in
            do {
                try Task.checkCancellation()
                let response = try await phone.rehearse(call, heard: input)
                guard !Task.isCancelled, heard == input else { return }
                result = response
                failure = nil
            } catch {
                guard !Task.isCancelled, heard == input else { return }
                failure = PhoneError.describe(error)
            }
            pending = nil
        }
    }
}

private struct RehearsalView: View {
    @EnvironmentObject private var phone: Phone
    @StateObject private var state = RehearsalState()
    let call: Call

    var body: some View {
        let ui = phone.language
        Form {
            if phone.calls.contains(call) && !phone.needsTranslation {
                Section {
                    Text(ui.text("rehearse.notice")).font(.subheadline)
                    Text(verbatim: call.goal)
                    LabeledContent(ui.text("language.call"), value: ui.name(of: call.language))
                }
                Section(ui.text("rehearse.recipient")) {
                    TextField(ui.text("rehearse.input"), text: $state.heard, axis: .vertical)
                        .autocorrectionDisabled().lineLimit(2...)
                    Text(ui.text("general.sensitive")).font(.footnote)
                    if !state.heard.isEmpty && !Rehearsal.validInput(state.heard) {
                        Text(ui.text("rehearse.invalid")).font(.footnote)
                    }
                    Button(ui.text("rehearse.run")) { state.run(phone, call: call) }
                        .disabled(!Rehearsal.validInput(state.heard) || state.pending != nil || phone.busy || !phone.callError.isEmpty)
                    if state.pending != nil { ProgressView(ui.text("checking")) }
                    if let failure = state.failure { Text(ui.text(failure)) }
                    if !phone.callError.isEmpty { Text(ui.text(phone.callError)) }
                }
                if let result = state.result {
                    if !result.opening.isEmpty {
                        Section(ui.text("rehearse.opening")) { Text(verbatim: result.opening) }
                    }
                    Section(ui.text("rehearse.result")) {
                        Text(ui.text("rehearse." + result.decision.rawValue)).font(.headline)
                        if let reply = result.reply { Text(verbatim: reply) }
                        BriefView(brief: result.brief)
                    }
                }
            } else {
                Text(ui.text("error.conflict"))
            }
        }.navigationTitle(ui.text("rehearse.title")).navigationBarTitleDisplayMode(.inline)
            .onDisappear { state.reset() }
    }
}

private struct CallRow: View {
    @EnvironmentObject private var phone: Phone
    let call: Call
    var body: some View {
        let ui = phone.language
        VStack(alignment: .leading, spacing: 5) {
            if !phone.needsTranslation, call.reported, let result = call.result {
                Text(verbatim: result).font(.headline)
            } else {
                Text(ui.text(call.statusTitle)).font(.headline).foregroundStyle(call.live ? Color.blue : Color.primary)
            }
            Text(call.number).monospacedDigit()
            if call.isAuto { Text(ui.text("auto.title")).font(.footnote) }
            if !phone.needsTranslation, let brief = call.brief {
                BriefView(brief: brief, compact: true)
            }
            if !phone.needsTranslation { Text(call.goal).lineLimit(2).font(.subheadline) }
            Text(Date(timeIntervalSince1970: Double(call.createdAt) / 1000), format: .dateTime.year().month().day().hour().minute())
                .font(.footnote).foregroundStyle(.secondary)
        }.padding(.vertical, 4)
    }
}

private struct HistoryView: View {
    @EnvironmentObject private var phone: Phone
    var body: some View {
        let ui = phone.language
        List {
            if !phone.callError.isEmpty { Text(ui.text(phone.callError)) }
            if phone.calls.isEmpty && !phone.busy { Text(ui.text("history.empty")) }
            ForEach(phone.calls) { call in
                NavigationLink { CallView(id: call.id) } label: { CallRow(call: call) }
            }
        }.navigationTitle(ui.text("history")).refreshable { await phone.resume() }
    }
}

@MainActor private final class Approval: ObservableObject {
    @Published var call: Call?
}

@MainActor private final class PreviewState: ObservableObject {
    @Published var loading = false
    @Published var text: String?
    @Published var error: String?
}

private struct OpeningPreview: View {
    @EnvironmentObject private var phone: Phone
    @StateObject private var preview = PreviewState()
    let call: Call

    var body: some View {
        let ui = phone.language
        Section {
            Button(ui.text("general.preview")) {
                preview.loading = true
                preview.error = nil
                Task {
                    defer { preview.loading = false }
                    do { preview.text = try await phone.preview(call) }
                    catch { preview.error = PhoneError.describe(error) }
                }
            }.disabled(preview.loading || phone.busy)
            if preview.loading { ProgressView(ui.text("general.preparing")) }
            if let error = preview.error { Text(ui.text(error)).font(.footnote) }
            if let text = preview.text { Text(verbatim: text) }
            Text(ui.text("general.previewNote")).font(.footnote)
            if call.isAuto {
                NavigationLink(ui.text("rehearse.title")) { RehearsalView(call: call) }
            }
        }
    }
}

@MainActor private final class LineDraft: ObservableObject {
    @Published var line: String { didSet { review = nil } }
    @Published var review: String?

    init(_ suggestion: String?) {
        let proposed = suggestion ?? ""
        line = Call.validLine(proposed) ? proposed : ""
    }
}

private struct GeneralTurn: View {
    @EnvironmentObject private var phone: Phone
    let call: Call
    @StateObject private var draft: LineDraft

    init(call: Call) {
        self.call = call
        _draft = StateObject(wrappedValue: LineDraft(call.isAuto && !call.opening ? nil : call.suggestion))
    }

    var body: some View {
        let ui = phone.language
        if call.spoke, let heard = call.heard {
            Section(ui.text("general.heard")) {
                Text(verbatim: heard)
                if call.isAuto { Text(ui.text("auto.decision")).font(.subheadline.bold()) }
            }
        }
        Section(ui.text(call.opening ? "general.opening" : "general.reply")) {
            if call.choices.contains(.say) {
                if call.opening && call.isAuto { Text(ui.text(call.suggestion == nil ? "auto.fallback" : "auto.first")).font(.subheadline) }
                Text(ui.text("general.warning")).font(.footnote)
                TextField(ui.text("general.write"), text: $draft.line, axis: .vertical)
                    .lineLimit(2...).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .accessibilityLabel(ui.text("general.write"))
                if !Call.validLine(draft.line) { Text(ui.text("general.lineInvalid")).font(.footnote) }
                Button(ui.text("general.check")) { draft.review = draft.line }
                    .disabled(!Call.validLine(draft.line))
                    .alert(ui.text(call.opening ? "call.now" : "general.speak"), isPresented: Binding(
                        get: { draft.review != nil }, set: { if !$0 { draft.review = nil } }
                    ), presenting: draft.review) { exact in
                        Button(ui.text(call.opening ? "general.dial" : Call.Action.say.title)) {
                            guard draft.line == exact else { return }
                            Task { await phone.mutate(call, .respond(.say, text: exact)) }
                        }
                        Button(ui.text("cancel"), role: .cancel) {}
                    } message: { exact in
                        Text(verbatim: call.number + "\n\n" + exact)
                    }
            }
            ForEach(call.choices.filter { $0 != .say }, id: \.rawValue) { choice in
                Button(ui.text(call.opening && choice == .done ? "general.cancel" : choice.title)) {
                    Task { await phone.mutate(call, .respond(choice)) }
                }
            }
        }.disabled(phone.busy || !phone.callError.isEmpty)
    }
}

extension Call {
    fileprivate var approvalTitle: String {
        if isAuto { return "auto.confirm" }
        return general ? "general.prepareTitle" : "call.now"
    }

    fileprivate var approvalAction: String {
        if isAuto { return "auto.approve" }
        return general ? "general.prepare" : "call.approve"
    }
}

struct CallView: View {
    let id: String
    @EnvironmentObject private var phone: Phone
    @StateObject private var approval = Approval()
    var body: some View {
        let ui = phone.language
        List {
            if let call = phone.calls.first(where: { $0.id == id }) {
                if !call.live && call.status != .draft && !phone.needsTranslation {
                    if let brief = call.brief {
                        Section(ui.text("brief.title")) { BriefView(brief: brief) }
                    }
                    Section(ui.text(call.reported ? "call.report" : "call.record")) {
                        if let result = call.result { Text(verbatim: result).font(.headline) }
                        if call.usagePending == true {
                            Text(ui.text("call.held")).font(.subheadline)
                        } else if let minutes = call.chargedMinutes, minutes >= 0 {
                            LabeledContent(ui.text("call.deducted"), value: ui.text("minutes", minutes))
                        }
                        if call.status == .completed {
                            Text(ui.text(call.general ? "general.verify" : (call.reported ? "call.reportNotice" : "call.verify")))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                Section(ui.text(call.statusTitle)) {
                    LabeledContent(ui.text("country"), value: DialRegion.name(call.mode, ui))
                    Text(call.number).font(.title2.monospacedDigit()).textSelection(.enabled)
                    if call.isAuto { Text(ui.text("auto.title")).font(.headline) }
                    LabeledContent(ui.text("language.call"), value: ui.name(of: call.language))
                    if !phone.needsTranslation {
                        if call.general { Text(ui.text("general.goal")).font(.subheadline.bold()) }
                        Text(verbatim: call.goal)
                    }
                }
                if !phone.callError.isEmpty {
                    Section {
                        Text(ui.text(phone.callError))
                        Text(ui.text("error.review"))
                        Button(ui.text("call.retry")) { Task { await phone.resume() } }
                    }
                }
                if call.status == .draft && !phone.needsTranslation {
                    if call.general && phone.account?.testBalance != nil { OpeningPreview(call: call).id(call.id) }
                    Section(ui.text("call.before")) {
                        Text(ui.text(Disclosure.voice))
                        if call.general {
                            ConversationScope(automatic: call.isAuto)
                        } else {
                            Text(call.kind == "refund" ? ui.text("call.refund") : ui.text("call.book"))
                        }
                        Text(ui.text("account.permission"))
                        Text(ui.text("call.transcript"))
                        Text(ui.text("call.charges", phone.account?.callLimit ?? 5))
                        Text(ui.text(call.general ? "general.separate" : "call.separate"))
                        if call.canApprove && phone.account?.canDial(call.number, mode: call.mode) == true && !phone.calls.contains(where: \.live) {
                            Button(ui.text(call.general && !call.isAuto ? "general.prepare" : "call.review")) {
                                approval.call = call
                            }.disabled(phone.busy || !phone.callError.isEmpty)
                        } else {
                            Text(ui.text("call.unavailable"))
                            Button(ui.text("call.refresh")) { Task { await phone.resume() } }.disabled(phone.busy)
                        }
                    }.font(.subheadline)
                }
                if call.general && call.status == .waiting && !phone.needsTranslation {
                    // A different call or turn must discard both the edit and its confirmation.
                    GeneralTurn(call: call).id(call)
                } else if call.preparing && !phone.needsTranslation {
                    ProgressView(ui.text("general.preparing"))
                } else if call.live && !phone.needsTranslation {
                    Section(ui.text("call.live")) {
                        if call.isAuto {
                            Text(ui.text("auto.active"))
                        } else {
                            if let prompt = call.prompt { Text(verbatim: prompt) } else { Text(ui.text("call.listening")) }
                            Text(ui.text("call.warning")).font(.footnote).foregroundStyle(.secondary)
                        }
                        ForEach(call.choices, id: \.rawValue) { choice in
                            Button(ui.text(choice.title)) { Task { await phone.mutate(call, .respond(choice)) } }
                                .disabled(phone.busy || !phone.callError.isEmpty)
                        }
                    }
                }
                if (call.live || call.status == .draft) &&
                    (!call.opening || !call.choices.contains(.done) || !phone.callError.isEmpty || phone.needsTranslation) {
                    Button(ui.text(call.live && !call.opening && !call.preparing ? "call.stop" : "call.cancel"), role: .destructive) {
                        Task { await phone.mutate(call, .cancel) }
                    }.disabled(phone.busy)
                }
                if phone.busy { ProgressView(ui.text("checking")) }
            } else { Text(ui.text("history.error")) }
        }.navigationTitle(ui.text("call.title")).navigationBarTitleDisplayMode(.inline)
            .task(id: id) { await phone.inspect(id) }
            .onChange(of: phone.calls.first { $0.id == id }) { approval.call = nil }
            .alert(
                ui.text(approval.call?.approvalTitle ?? "call.now"),
                isPresented: Binding(
                    get: { approval.call != nil }, set: { if !$0 { approval.call = nil } }
                ), presenting: approval.call
            ) { call in
                Button(ui.text(call.approvalAction)) { Task { await phone.mutate(call, .approve) } }
                Button(ui.text("cancel"), role: .cancel) {}
            } message: { call in
                let consent = ui.text("call.consent", call.number, call.goal, ui.name(of: call.language), phone.account?.callLimit ?? 5)
                Text(verbatim: call.isAuto ? ui.text("auto.immediate") + "\n\n" + consent : consent)
            }
    }
}
