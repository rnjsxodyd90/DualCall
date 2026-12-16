import Foundation
import Combine
import Security
#if os(iOS)
import StoreKit
#endif

struct Commerce: Decodable, Equatable {
    private(set) var eligible = false, purchaseEnabled = false
    private(set) var dailyMinutes = 0, remainingToday = 0, maxCallMinutes = 0, dailyCalls = 0
    private(set) var regions: [String] = []
    // nil: any ordinary number in `regions`. A list: only these numbers.
    private(set) var allowedNumbers: [String]? = []

    private enum Field: String, CodingKey {
        case eligible, purchaseEnabled, dailyMinutes, remainingToday, maxCallMinutes, dailyCalls, regions, allowedNumbers
    }
    // Never throws: one missing or malformed field leaves the whole block closed, and the account still loads.
    init(from decoder: Decoder) {
        guard let c = try? decoder.container(keyedBy: Field.self),
              let eligible = try? c.decode(Bool.self, forKey: .eligible),
              let purchaseEnabled = try? c.decode(Bool.self, forKey: .purchaseEnabled),
              let dailyMinutes = try? c.decode(Int.self, forKey: .dailyMinutes),
              let remainingToday = try? c.decode(Int.self, forKey: .remainingToday),
              let maxCallMinutes = try? c.decode(Int.self, forKey: .maxCallMinutes),
              let dailyCalls = try? c.decode(Int.self, forKey: .dailyCalls),
              let regions = try? c.decode([String].self, forKey: .regions),
              c.contains(.allowedNumbers) else { return }
        // Only an explicit JSON null opens the list. A missing key or a wrong type stays closed.
        if (try? c.decodeNil(forKey: .allowedNumbers)) == true { allowedNumbers = nil }
        else if let numbers = try? c.decode([String].self, forKey: .allowedNumbers) { allowedNumbers = numbers }
        else { return }
        (self.eligible, self.purchaseEnabled, self.regions) = (eligible, purchaseEnabled, regions)
        (self.dailyMinutes, self.remainingToday, self.maxCallMinutes, self.dailyCalls) = (dailyMinutes, remainingToday, maxCallMinutes, dailyCalls)
    }

    var validLimits: Bool {
        dailyMinutes > 0 && dailyCalls > 0 && maxCallMinutes > 0 && (0...dailyMinutes).contains(remainingToday)
    }
    var supported: Bool {
        guard eligible, validLimits, !regions.isEmpty,
              regions.allSatisfy({ $0 != "KR" && DialRegion.all[$0] != nil }) else { return false }
        guard let allowedNumbers else { return true }
        return !allowedNumbers.isEmpty && allowedNumbers.allSatisfy { number in
            regions.contains { DialRegion.all[$0]?.international(number) == number }
        }
    }
}

struct Account: Decodable {
    let userId: UUID
    let username: String
    let includedMinutes, packMinutes: Int
    let callsEnabled, billingEnabled: Bool
    let billingEnvironment: String?
    struct TestBalance: Decodable { let includedMinutes, packMinutes: Int }
    let testBalance: TestBalance?
    let commerce: Commerce?
    var canBuy: Bool {
        guard valid, billingEnabled else { return false }
        if billingEnvironment == "Sandbox" { return testBalance != nil }
        guard billingEnvironment == "Production", callsEnabled, testBalance == nil, let commerce else { return false }
        return commerce.supported && commerce.remainingToday > 0 && commerce.purchaseEnabled
    }
    var callLimit: Int { commerce?.maxCallMinutes ?? 5 }
    // Without a commerce block, the owner path keeps its two original destinations.
    func dials(_ mode: String) -> Bool { commerce?.regions.contains(mode) ?? (mode == "NL" || mode == "KR") }
    func canDial(_ number: String, mode: String) -> Bool {
        guard callsEnabled, includedMinutes > 0 || packMinutes > 0, dials(mode),
              DialRegion.all[mode]?.international(number) == number else { return false }
        guard let commerce else { return billingEnvironment != "Production" }
        return commerce.supported && commerce.remainingToday > 0 && commerce.allowedNumbers?.contains(number) != false
    }
    var valid: Bool { includedMinutes >= 0 && packMinutes >= 0 && includedMinutes <= Int.max - packMinutes }
}

struct CallBrief: Decodable, Hashable {
    let summary: String?
    let questions: [String]?
    let answers: [String]
    let reason: String
    let automaticTurns: Int
    let ownerTurns: Int

    var reasonTitle: String {
        switch reason {
        case "answered": "brief.answered"
        case "ended": "brief.ended"
        case "review": "brief.review"
        case "stopped": "brief.stopped"
        default: "brief.unclear"
        }
    }
}

struct Rehearsal: Decodable {
    enum Decision: String, Decodable {
        case ask, finish, review, stop
    }
    let opening: String
    let reply: String?
    let decision: Decision
    let brief: CallBrief

    static func validInput(_ text: String) -> Bool {
        (1...350).contains(text.unicodeScalars.count) && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && text.rangeOfCharacter(from: .newlines.union(.controlCharacters)) == nil
    }
}

struct Call: Decodable, Identifiable, Hashable {
    enum Status: String, Decodable {
        case draft, calling, waiting, completed, cancelled, failed, uncertain
        var title: String {
            switch self {
            case .draft: "status.draft"
            case .calling: "status.calling"
            case .waiting: "status.waiting"
            case .completed: "status.completed"
            case .cancelled: "status.cancelled"
            case .failed: "status.failed"
            case .uncertain: "status.uncertain"
            }
        }
    }
    let id, mode, kind, number, goal: String
    let language: PadoLanguage
    let status: Status
    let createdAt: Int64
    let result: String?
    let report: String?
    let automatic: Bool?
    let brief: CallBrief?
    var isAuto: Bool { automatic == true }
    let dialAllowed, usagePending: Bool?
    let chargedMinutes: Int?
    var reported: Bool {
        status == .completed && result?.isEmpty == false &&
        ((kind == "book" && report == "booking_reported") || (kind == "refund" && report == "refund_received"))
    }
    let turn: Int
    let actions: [String]
    let prompt, suggestion, heard: String?
    var general: Bool { kind == "general" }
    var spoke: Bool { heard?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
    var opening: Bool { general && status == .waiting && turn == 1 && !spoke }
    var preparing: Bool { general && status == .calling && turn == 0 }
    var statusTitle: String {
        if preparing { return "general.preparing" }
        if isAuto && status == .waiting && spoke { return "auto.paused" }
        return opening ? "general.opening" : status.title
    }

    static func normalizeGoal(_ text: String) -> String {
        text.unicodeScalars.split(whereSeparator: { $0.properties.isWhitespace }).map(String.init).joined(separator: " ")
    }
    static func validLine(_ text: String, length: ClosedRange<Int> = 1...350) -> Bool {
        let scalars = text.unicodeScalars
        return length.contains(scalars.count) && scalars.first?.properties.isWhitespace == false &&
            scalars.last?.properties.isWhitespace == false && !text.contains("<") && !text.contains(">") &&
            !scalars.contains { [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) } &&
            text.range(of: #"(?i)\A(?:(?:BOOK|REFUND|SAY)(?: [0-9]+)?|DONE|REPEAT|STATUS)\z"#, options: .regularExpression) == nil
    }
    static func validGoal(_ text: String) -> Bool {
        validLine(text, length: 3...500) && text == normalizeGoal(text)
    }
    var live: Bool { status == .calling || status == .waiting }
    var canApprove: Bool {
        status == .draft && dialAllowed == true && (!isAuto || general)
            && (general ? Self.validGoal(goal) : ["book", "refund"].contains(kind))
            && number.range(of: #"\A\+[1-9][0-9]{1,14}\z"#, options: .regularExpression) != nil
    }
    var path: String? {
        guard id.range(of: #"\A[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) != nil else { return nil }
        return "calls/" + id
    }
    enum Action: String {
        case say = "SAY", book = "BOOK", refund = "REFUND", repeatWords = "REPEAT", status = "STATUS", done = "DONE"
        var title: String {
            switch self {
            case .say: "action.say"
            case .book: "action.book"
            case .refund: "action.refund"
            case .repeatWords: "action.repeat"
            case .status: "action.status"
            case .done: "action.done"
            }
        }
    }
    var choices: [Action] {
        guard status == .waiting, turn >= 0 else { return [] }
        let allowed: [Action]
        if general {
            allowed = spoke ? [.say, .repeatWords, .done] : [.say, .done]
        } else {
            guard prompt?.isEmpty == false, kind == "book" || kind == "refund" else { return [] }
            allowed = [kind == "book" ? .book : .refund, .repeatWords, .status, .done]
        }
        return allowed.filter { actions.contains($0.rawValue) }
    }
}

struct PhoneError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { PadoLanguage.saved.text(message) }
    static func describe(_ error: Error) -> String {
        (error as? PhoneError)?.message ?? "error.connection"
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    // Only private test builds bundle an anchor. Never change device-wide trust.
    private let anchor = Bundle.main.url(forResource: "PadoPrivateCA", withExtension: "der")
        .flatMap { try? Data(contentsOf: $0) }
    private let endpoint = Bundle.main.url(forResource: "PadoOrigin", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }.flatMap { URL(string: $0) }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let anchor, !anchor.isEmpty else { return completionHandler(.performDefaultHandling, nil) }
        guard let endpoint, endpoint.scheme == "https", space.host == endpoint.host,
              space.port == (endpoint.port ?? 443), let trust = space.serverTrust,
              let ca = SecCertificateCreateWithData(nil, anchor as CFData),
              SecTrustSetAnchorCertificates(trust, [ca] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil) else {
            return completionHandler(.cancelAuthenticationChallenge, nil)
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

private struct SessionKey {
    let origin: URL
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "nl.dualcall.ios.session",
         kSecAttrAccount as String: origin.absoluteString]
    }
    func read() throws -> String? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let token = String(data: data, encoding: .utf8) else { throw PhoneError("error.keychainRead") }
        return token
    }
    func write(_ token: String?) throws {
        var status = SecItemDelete(query as CFDictionary)
        if let token {
            var q = query
            q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            q[kSecValueData as String] = Data(token.utf8)
            status = SecItemAdd(q as CFDictionary, nil)
        } else if status == errSecItemNotFound { return }
        guard status == errSecSuccess else { throw PhoneError("error.keychainWrite") }
    }
}

@MainActor final class Phone: ObservableObject {
    static func parseOrigin(_ raw: String) -> URL? {
        guard let c = URLComponents(string: raw, encodingInvalidCharacters: false), let host = c.host,
              !host.isEmpty, c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              c.path.isEmpty || c.path == "/", (1...65535).contains(c.port ?? 443),
              !raw.contains("%"), !raw.hasSuffix(":"), let url = c.url else { return nil }
        #if DEBUG
        if c.scheme == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host) { return url }
        #endif
        return c.scheme == "https" ? url : nil
    }
    static func valid(_ username: String, _ password: String) -> Bool {
        username.range(of: #"\A[A-Za-z0-9_-]{3,32}\z"#, options: .regularExpression) != nil &&
        (12...128).contains(password.unicodeScalars.count)
    }
    let origin = Bundle.main.url(forResource: "PadoOrigin", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }.flatMap(Phone.parseOrigin)
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()
    @Published private(set) var language = PadoLanguage.saved
    @Published private(set) var needsTranslation = false
    @Published private(set) var account: Account?
    @Published private(set) var calls: [Call] = []
    @Published private(set) var busy = false
    @Published private var token: String?
    var signedIn: Bool { token != nil }
    @Published var error = ""
    @Published var callError = ""
    private var revision = 0
    private var balanceRevision = 0
    private struct Failure: Decodable { let error: String }
    private struct Config: Decodable { let registrationEnabled: Bool }
    private struct Registration: Encodable {
        let username, password: String
        let acceptedTerms: Bool
    }
    private struct Login: Decodable { let token: String; let userId: UUID }
    private struct History: Decodable { let calls: [Call] }
    private struct Draft: Encodable { let request: [String: String]; let requestId: UUID }
    private struct Approval: Encodable {
        let number: String
        let consent = true
        let recipientPermission = true
        let automatic: Bool?
    }
    private struct Reply: Encodable { let turn: Int; let action: String; let text: String? }

    func changeLanguage(_ choice: PadoLanguage) {
        guard !busy, choice != language else { return }
        UserDefaults.standard.set(choice.rawValue, forKey: PadoLanguage.preference)
        language = choice
        guard account != nil else { return }
        // Ignore in-flight polls. Keep cancellation available if translated history fails to load.
        revision += 1
        needsTranslation = !calls.isEmpty
        busy = true
        Task {
            await history()
            busy = false
        }
    }

    func registrationAvailable() async -> Bool {
        guard !signedIn else { return false }
        return (try? await JSONDecoder().decode(Config.self, from: send("config")))?.registrationEnabled == true
    }

    private func send(_ path: String, _ method: String = "GET", _ body: Data? = nil, sandbox: Bool = false) async throws -> Data {
        let credential = token
        let anonymous = path == "register" || path == "login" || path == "config"
        guard let origin, anonymous || credential != nil else { throw PhoneError("error.config") }
        var request = URLRequest(url: origin.appendingPathComponent("v1/" + path))
        request.httpMethod = method
        // App distribution selects the account view. Each signed transaction selects its own verifier.
        var testStore = path == "purchases" && sandbox
        #if os(iOS)
        if path == "me", method == "GET", case .verified(let app) = try? await AppTransaction.shared {
            testStore = CaptureStore.map(app.environment) == .sandbox
        }
        #endif
        if testStore { request.setValue("Sandbox", forHTTPHeaderField: "X-Pado-Store") }
        request.setValue(language.rawValue, forHTTPHeaderField: "Accept-Language")
        if method == "GET", path.hasPrefix("calls/") { request.timeoutInterval = 5 }
        if let credential, !anonymous { request.setValue("Bearer " + credential, forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard credential == token, let http = response as? HTTPURLResponse else { throw CancellationError() }
        guard (200...299).contains(http.statusCode) else {
            let code = (try? JSONDecoder().decode(Failure.self, from: data))?.error ?? ""
            if !anonymous && http.statusCode == 401 {
                try clear()
                throw PhoneError("error.session")
            }
            if path == "register" && http.statusCode == 403 { throw PhoneError("account.closed") }
            let messages = ["unavailable":"error.unavailable", "invalid_request":"error.invalid",
                            "credentials":"error.credentials", "conflict":"error.conflict",
                            "expired":"error.expired", "limit":"error.limit",
                            "not_allowed":"error.denied", "unverified":"error.unverified"]
            throw PhoneError(messages[code] ?? "error.rejected")
        }
        return data
    }
    private func post<T: Decodable>(_ path: String, _ body: some Encodable) async throws -> T {
        try await JSONDecoder().decode(T.self, from: send(path, "POST", JSONEncoder().encode(body)))
    }
    private func clear() throws {
        needsTranslation = false
        token = nil; account = nil; calls = []; error = ""; callError = ""; revision += 1; balanceRevision += 1
        if let origin { try SessionKey(origin: origin).write(nil) }
    }
    func authenticate(username: String, password: String, register: Bool, acceptedTerms: Bool = false) async {
        guard let origin, !busy, token == nil, Self.valid(username, password) else { return }
        busy = true; defer { busy = false }; error = ""
        do {
            let login: Login
            if register {
                guard acceptedTerms, await registrationAvailable() else { throw PhoneError("account.closed") }
                login = try await post("register", Registration(username: username, password: password, acceptedTerms: acceptedTerms))
            } else {
                login = try await post("login", ["username": username, "password": password])
            }
            guard !login.token.isEmpty, login.token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw PhoneError("error.login") }
            token = login.token
            do {
                let me = try await JSONDecoder().decode(Account.self, from: send("me"))
                guard me.valid, me.userId == login.userId else { throw PhoneError("error.account") }
                try SessionKey(origin: origin).write(login.token)
                account = me
            } catch { token = nil; throw error }
            await history()
        } catch { self.error = PhoneError.describe(error) }
    }
    func resume() async {
        guard let origin, !busy else { return }
        busy = true; revision += 1; defer { busy = false }
        do {
            if token == nil { token = try SessionKey(origin: origin).read() }
            guard token != nil else { return }
            try await refreshBalance()
            await history()
        } catch { self.error = PhoneError.describe(error) }
    }
    func signOut(delete: Bool) async {
        guard !busy, token != nil, !calls.contains(where: \.live) else { return }
        busy = true; defer { busy = false }
        do {
            if delete { _ = try await send("me", "DELETE") }
            else { _ = try await send("logout", "POST", Data("{}".utf8)) }
            try clear()
        } catch {
            self.error = PhoneError.describe(error)
            if !delete, token != nil, !(error is PhoneError) {
                do { try clear(); self.error = "error.logout" }
                catch { self.error = PhoneError.describe(error) }
            }
        }
    }
    @discardableResult func refreshBalance() async throws -> Bool {
        balanceRevision += 1; let seq = balanceRevision
        let me = try await JSONDecoder().decode(Account.self, from: send("me"))
        guard seq == balanceRevision else { return false }
        guard me.valid, account == nil || account?.userId == me.userId else { throw PhoneError("error.balance") }
        account = me; error = ""
        return true
    }
    func redeem(_ signed: String, user: UUID, sandbox: Bool) async throws {
        let environment = sandbox ? "Sandbox" : "Production"
        guard account?.billingEnabled == true, account?.userId == user,
              account?.billingEnvironment == environment else { throw CancellationError() }
        let body = try JSONEncoder().encode(["signedTransaction": signed])
        let data = try await send("purchases", "POST", body, sandbox: sandbox)
        let me = try JSONDecoder().decode(Account.self, from: data)
        guard me.valid, me.userId == user, account?.userId == user,
              account?.billingEnvironment == environment, me.billingEnvironment == environment else { throw PhoneError("error.transaction") }
        balanceRevision += 1; account = me
    }
    private func history() async {
        let seq = revision
        do {
            let history = try await JSONDecoder().decode(History.self, from: send("calls"))
            guard seq == revision else { return }
            for next in history.calls where calls.contains(where: { $0.id == next.id && $0.isAuto != next.isAuto }) {
                throw PhoneError("error.call")
            }
            needsTranslation = false
            calls = history.calls.filter { $0.path != nil }; callError = ""
        } catch { if seq == revision { callError = PhoneError.describe(error) } }
    }
    func create(_ request: [String: String], id: UUID) async -> String? {
        guard !busy, !needsTranslation, account != nil else { return nil }
        if let mode = request["conversation"], mode != "auto" || request["kind"] != "general" {
            callError = "error.draft"
            return nil
        }
        if request["kind"] == "general", !Call.validGoal(request["goal"] ?? "") {
            callError = "general.invalid"; return nil
        }
        busy = true; revision += 1; defer { busy = false }; callError = ""
        do {
            let call: Call = try await post("calls", Draft(request: request, requestId: id))
            let raw = request["number"] ?? ""
            guard let expected = DialRegion.all[request["mode"] ?? ""]?.international(raw) else { throw PhoneError("error.draft") }
            guard call.path != nil, call.mode == request["mode"], call.kind == request["kind"],
                call.language.rawValue == request["language"], call.number == expected,
                call.isAuto == (request["conversation"] == "auto"),
                !call.general || call.goal == request["goal"]
            else { throw PhoneError("error.draft") }
            calls.removeAll { $0.id == call.id }; calls.insert(call, at: 0)
            return call.id
        } catch { callError = PhoneError.describe(error); return nil }
    }
    func preview(_ call: Call) async throws -> String {
        struct Preview: Decodable { let suggestion: String }
        guard call.general, call.status == .draft, let path = call.path, calls.contains(call),
              !busy, !needsTranslation else { throw PhoneError("error.conflict") }
        let response: Preview = try await post(path + "/preview", [String:String]())
        guard calls.contains(call), Call.validLine(response.suggestion) else { throw PhoneError("error.unavailable") }
        return response.suggestion
    }
    func rehearse(_ call: Call, heard: String) async throws -> Rehearsal {
        guard call.general, call.isAuto, call.status == .draft, let path = call.path, calls.contains(call),
            !busy, !needsTranslation, callError.isEmpty
        else { throw PhoneError("error.conflict") }
        guard Rehearsal.validInput(heard) else { throw PhoneError("rehearse.invalid") }
        let seq = revision
        let result: Rehearsal = try await post(path + "/rehearse", ["heard": heard])
        guard seq == revision, calls.contains(call) else { throw PhoneError("error.conflict") }
        guard (result.decision == .review && result.opening.isEmpty) || Call.validLine(result.opening),
            result.reply.map({ Call.validLine($0) }) ?? true
        else { throw PhoneError("error.unavailable") }
        return result
    }
    enum Command: Equatable { case approve, cancel, respond(Call.Action, text: String? = nil) }
    func mutate(_ call: Call, _ command: Command) async {
        guard !busy, let path = call.path, calls.contains(call) else { return }
        guard command == .cancel || (!needsTranslation && callError.isEmpty) else { return }
        busy = true; revision += 1; defer { busy = false }; callError = ""
        do {
            let next: Call
            switch command {
            case .approve:
                guard account?.canDial(call.number, mode: call.mode) == true, call.canApprove, !calls.contains(where: \.live) else { return }
                next = try await post(path + "/approve", Approval(number: call.number, automatic: call.isAuto ? true : nil))
            case .cancel:
                guard call.live || call.status == .draft else { return }
                next = try await post(path + "/cancel", [String:String]())
            case .respond(let choice, let text):
                guard call.choices.contains(choice) else { return }
                if choice == .say {
                    guard let text, Call.validLine(text) else { return }
                } else if text != nil { return }
                next = try await post(path + "/respond", Reply(turn: call.turn, action: choice.rawValue, text: text))
            }
            if needsTranslation { await history() }
            else { try apply(next, to: call) }
            if !next.live { await updateMinutes() }
        } catch {
            guard account != nil else { self.error = PhoneError.describe(error); return }
            let notice = PhoneError.describe(error)
            await fetch(call)
            if calls.contains(call), callError.isEmpty { callError = notice }
        }
    }
    private func apply(_ next: Call, to call: Call) throws {
        guard next.id == call.id, next.number == call.number, next.goal == call.goal, next.isAuto == call.isAuto,
            next.language == call.language, next.mode == call.mode, next.kind == call.kind, let index = calls.firstIndex(of: call)
        else { throw CancellationError() }
        calls[index] = next; callError = ""
    }
    private func updateMinutes() async {
        do { try await refreshBalance() }
        catch { if !Task.isCancelled { self.error = PhoneError.describe(error) } }
    }
    func inspect(_ id: String) async {
        guard !busy, let call = calls.first(where: { $0.id == id }), !call.live else { return }
        await fetch(call)
    }
    private func fetch(_ call: Call) async {
        guard let path = call.path else { return }
        if needsTranslation { await history(); return }
        let seq = revision
        do {
            let next = try await JSONDecoder().decode(Call.self, from: send(path))
            guard seq == revision, calls.contains(call) else { return }
            try apply(next, to: call)
            if call.live && !next.live { await updateMinutes() }
        } catch {
            if seq == revision && !Task.isCancelled { callError = "error.call" }
        }
    }
    func monitor() async {
        while !Task.isCancelled, account != nil {
            for call in calls where call.live && !busy { await fetch(call) }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }
}
