import SwiftUI

@MainActor private final class AccountForm: ObservableObject {
    @Published var username = ""
    @Published var password = ""
    @Published var register = false
    @Published var deleting = false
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
                if me.billingEnabled {
                    StoreSection(me: me)
                } else { Text(ui.text("account.noStore")) }
            } else if !phone.signedIn {
                Section {
                    Picker(ui.text("account"), selection: $form.register) {
                        Text(ui.text("account.login")).tag(false); Text(ui.text("account.register")).tag(true)
                    }.pickerStyle(.segmented)
                    TextField(ui.text("account.username"), text: $form.username).textContentType(.username)
                        .keyboardType(.asciiCapable).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField(ui.text("account.password"), text: $form.password).textContentType(form.register ? .newPassword : .password)
                    Text(ui.text("account.rules")).font(.footnote)
                    Button(form.register ? ui.text("account.create") : ui.text("account.login")) {
                        let secret = form.password, username = form.username, register = form.register
                        form.password = ""
                        Task { await phone.authenticate(username: username, password: secret, register: register) }
                    }.disabled(!Phone.valid(form.username, form.password))
                }
                if let origin = phone.origin {
                    Text(ui.text("account.storage", origin.absoluteString)).font(.footnote)
                    if origin.scheme == "http" { Text(ui.text("account.insecure")) }
                }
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

private struct CallRow: View {
    @EnvironmentObject private var phone: Phone
    let call: Call
    var body: some View {
        let ui = phone.language
        VStack(alignment: .leading, spacing: 5) {
            Text(ui.text(call.status.title)).font(.headline).foregroundStyle(call.live ? Color.blue : Color.primary)
            Text(call.number).monospacedDigit()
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

struct CallView: View {
    let id: String
    @EnvironmentObject private var phone: Phone
    @StateObject private var approval = Approval()
    var body: some View {
        let ui = phone.language
        List {
            if let call = phone.calls.first(where: { $0.id == id }) {
                Section(ui.text(call.status.title)) {
                    Text(call.number).font(.title2.monospacedDigit()).textSelection(.enabled)
                    LabeledContent(ui.text("language.call"), value: ui.name(of: call.language))
                    if !phone.needsTranslation { Text(call.goal) }
                }
                if !phone.callError.isEmpty {
                    Section {
                        Text(ui.text(phone.callError))
                        Text(ui.text("error.review"))
                        Button(ui.text("call.retry")) { Task { await phone.resume() } }
                    }
                }
                if call.status == .draft && !phone.needsTranslation {
                    Section(ui.text("call.before")) {
                        Text(ui.text(Disclosure.voice))
                        Text(call.kind == "refund" ? ui.text("call.refund") : ui.text("call.book"))
                        Text(ui.text("call.transcript"))
                        Text(ui.text("call.charges"))
                        Text(ui.text("call.separate"))
                        if call.canApprove && phone.account?.callsEnabled == true && !phone.calls.contains(where: \.live) {
                            Button(ui.text("call.review")) { approval.call = call }
                                .disabled(phone.busy || !phone.callError.isEmpty)
                        } else { Text(ui.text("call.unavailable")) }
                    }.font(.subheadline)
                }
                if call.live && !phone.needsTranslation {
                    Section(ui.text("call.live")) {
                        if let prompt = call.prompt { Text(verbatim: prompt) }
                        else { Text(ui.text("call.listening")) }
                        Text(ui.text("call.warning"))
                            .font(.footnote).foregroundStyle(.secondary)
                        ForEach(call.choices, id: \.rawValue) { choice in
                            Button(ui.text(choice.title)) { Task { await phone.mutate(call, .respond(choice)) } }
                                .disabled(phone.busy || !phone.callError.isEmpty)
                        }
                    }
                }
                if call.live || call.status == .draft {
                    Button(call.live ? ui.text("call.stop") : ui.text("call.cancel"), role: .destructive) {
                        Task { await phone.mutate(call, .cancel) }
                    }.disabled(phone.busy)
                } else {
                    Section(ui.text("call.record")) {
                        if !phone.needsTranslation, let result = call.result { Text(verbatim: result) }
                        Text(ui.text("call.verify"))
                    }
                }
                if phone.busy { ProgressView(ui.text("checking")) }
            } else { Text(ui.text("history.error")) }
        }.navigationTitle(ui.text("call.title")).navigationBarTitleDisplayMode(.inline)
            .task(id: id) { await phone.inspect(id) }
            .alert(ui.text("call.now"), isPresented: Binding(get: { approval.call != nil }, set: { if !$0 { approval.call = nil } }), presenting: approval.call) { call in
                Button(ui.text("call.approve")) { Task { await phone.mutate(call, .approve) } }
                Button(ui.text("cancel"), role: .cancel) {}
            } message: { call in Text(ui.text("call.consent", call.number, call.goal, ui.name(of: call.language))) }
    }
}
