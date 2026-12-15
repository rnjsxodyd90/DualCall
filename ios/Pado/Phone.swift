import Foundation
import Combine
import Security

struct Account: Decodable {
    let userId: UUID
    let username: String
    let includedMinutes, packMinutes: Int
    let callsEnabled, billingEnabled: Bool
    let billingEnvironment: String?
    var valid: Bool { includedMinutes >= 0 && packMinutes >= 0 && includedMinutes <= Int.max - packMinutes }
}

struct Call: Decodable, Identifiable, Equatable {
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
    let turn: Int
    let actions: [String]
    let prompt: String?
    var live: Bool { status == .calling || status == .waiting }
    var canApprove: Bool {
        status == .draft && ["book", "refund"].contains(kind) &&
        number.range(of: #"\A\+[1-9][0-9]{1,14}\z"#, options: .regularExpression) != nil &&
        ((mode == "KR" && number.hasPrefix("+82")) || (mode == "NL" && number.hasPrefix("+31")))
    }
    var path: String? {
        guard id.range(of: #"\A[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) != nil else { return nil }
        return "calls/" + id
    }
    enum Action: String, CaseIterable {
        case book = "BOOK", refund = "REFUND", repeatWords = "REPEAT", status = "STATUS", done = "DONE"
        var title: String {
            switch self {
            case .book: "action.book"
            case .refund: "action.refund"
            case .repeatWords: "action.repeat"
            case .status: "action.status"
            case .done: "action.done"
            }
        }
    }
    var choices: [Action] {
        guard status == .waiting, turn >= 0, prompt?.isEmpty == false else { return [] }
        return Action.allCases.filter { actions.contains($0.rawValue) &&
            ($0 != .book || kind == "book") && ($0 != .refund || kind == "refund") }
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
    private struct Login: Decodable { let token: String; let userId: UUID }
    private struct History: Decodable { let calls: [Call] }
    private struct Draft: Encodable { let request: [String: String]; let requestId: UUID }
    private struct Approval: Encodable { let number: String; let consent = true }
    private struct Reply: Encodable { let turn: Int; let action: String }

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

    private func send(_ path: String, _ method: String = "GET", _ body: Data? = nil) async throws -> Data {
        let credential = token
        let login = path == "register" || path == "login"
        guard let origin, login || credential != nil else { throw PhoneError("error.config") }
        var request = URLRequest(url: origin.appendingPathComponent("v1/" + path))
        request.httpMethod = method
        request.setValue(language.rawValue, forHTTPHeaderField: "Accept-Language")
        if method == "GET", path.hasPrefix("calls/") { request.timeoutInterval = 5 }
        if let credential, !login { request.setValue("Bearer " + credential, forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard credential == token, let http = response as? HTTPURLResponse else { throw CancellationError() }
        guard (200...299).contains(http.statusCode) else {
            let code = (try? JSONDecoder().decode(Failure.self, from: data))?.error ?? ""
            if !login && http.statusCode == 401 {
                try clear()
                throw PhoneError("error.session")
            }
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
    func authenticate(username: String, password: String, register: Bool) async {
        guard let origin, !busy, token == nil, Self.valid(username, password) else { return }
        busy = true; defer { busy = false }; error = ""
        do {
            let login: Login = try await post(register ? "register" : "login", ["username": username, "password": password])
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
    private func refreshBalance() async throws {
        balanceRevision += 1; let seq = balanceRevision
        let me = try await JSONDecoder().decode(Account.self, from: send("me"))
        guard seq == balanceRevision else { return }
        guard me.valid, account == nil || account?.userId == me.userId else { throw PhoneError("error.balance") }
        account = me; error = ""
    }
    func redeem(_ signed: String, user: UUID) async throws {
        guard account?.billingEnabled == true, account?.userId == user else { throw CancellationError() }
        let me: Account = try await post("purchases", ["signedTransaction": signed])
        guard me.valid, me.userId == user, account?.userId == user else { throw PhoneError("error.transaction") }
        balanceRevision += 1; account = me
    }
    private func history() async {
        let seq = revision
        do {
            let history = try await JSONDecoder().decode(History.self, from: send("calls"))
            guard seq == revision else { return }
            needsTranslation = false
            calls = history.calls.filter { $0.path != nil }; callError = ""
        } catch { if seq == revision { callError = PhoneError.describe(error) } }
    }
    func create(_ request: [String: String], id: UUID) async -> String? {
        guard !busy, !needsTranslation, account != nil else { return nil }
        busy = true; revision += 1; defer { busy = false }; callError = ""
        do {
            let call: Call = try await post("calls", Draft(request: request, requestId: id))
            let raw = request["number"] ?? ""
            let prefix = request["mode"] == "NL" ? "+31" : "+82"
            let expected = raw.hasPrefix("0") ? prefix + raw.dropFirst() : raw
            guard call.path != nil, call.mode == request["mode"], call.kind == request["kind"],
                  call.language.rawValue == request["language"], call.number == expected else { throw PhoneError("error.draft") }
            calls.removeAll { $0.id == call.id }; calls.insert(call, at: 0)
            return call.id
        } catch { callError = PhoneError.describe(error); return nil }
    }
    enum Command: Equatable { case approve, cancel, respond(Call.Action) }
    func mutate(_ call: Call, _ command: Command) async {
        guard !busy, let path = call.path, calls.contains(call) else { return }
        guard command == .cancel || (!needsTranslation && callError.isEmpty) else { return }
        busy = true; revision += 1; defer { busy = false }; callError = ""
        do {
            let next: Call
            switch command {
            case .approve:
                guard account?.callsEnabled == true, call.canApprove, !calls.contains(where: \.live) else { return }
                next = try await post(path + "/approve", Approval(number: call.number))
            case .cancel:
                guard call.live || call.status == .draft else { return }
                next = try await post(path + "/cancel", [String:String]())
            case .respond(let choice):
                guard call.choices.contains(choice) else { return }
                next = try await post(path + "/respond", Reply(turn: call.turn, action: choice.rawValue))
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
        guard next.id == call.id, next.number == call.number, next.goal == call.goal,
              next.language == call.language, next.mode == call.mode, next.kind == call.kind, let index = calls.firstIndex(of: call) else { throw CancellationError() }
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
