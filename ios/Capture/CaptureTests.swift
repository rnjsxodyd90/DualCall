// CAPTURE BRANCH ONLY. Hosts the real Pado views in the simulator and asks the runner for screenshots.
// It does not buy, approve or dial anything.
import XCTest
import SwiftUI
import UIKit
import StoreKit
import StoreKitTest
@testable import Pado

private struct Pushed: View {
    let content: AnyView
    @State private var path = [0]
    var body: some View {
        NavigationStack(path: $path) {
            Color.clear.navigationDestination(for: Int.self) { _ in content }
        }
    }
}

final class CaptureTests: XCTestCase {
    private let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private var lines: [String] = []

    @MainActor private func note(_ text: String) {
        lines.append(text)
        print("Capture: " + text)
        try? lines.joined(separator: "\n").write(to: docs.appendingPathComponent("capture-log.txt"), atomically: true, encoding: .utf8)
    }
    @MainActor private func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    @MainActor private func shot(_ name: String) async {
        await pause(1.2)
        let request = docs.appendingPathComponent("shot-\(name).req"), done = docs.appendingPathComponent("shot-\(name).done")
        try? Data().write(to: request)
        for _ in 0..<80 { if FileManager.default.fileExists(atPath: done.path) { return }; await pause(0.25) }
        note("TIMEOUT \(name)")
    }
    @MainActor private func window() async -> UIWindow? {
        for _ in 0..<60 {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            if let w = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.flatMap(\.windows).first { return w }
            await pause(0.5)
        }
        return nil
    }
    @MainActor private func show<V: View>(_ view: V, pushed: Bool, in window: UIWindow, phone: Phone, store: Store) async {
        let body = pushed ? AnyView(Pushed(content: AnyView(view))) : AnyView(view)
        // Same modifiers as PadoApp.body.
        window.rootViewController = UIHostingController(rootView: body.tint(.primary)
            .environment(\.locale, phone.language.locale).environmentObject(phone).environmentObject(store))
        window.makeKeyAndVisible()
        await pause(1.5)
    }
    @MainActor private func inputs(_ view: UIView) -> [UIView] {
        var own: [UIView] = []
        if view is UITextField { own = [view] }
        if let text = view as? UITextView, text.isEditable { own = [view] }
        return own + view.subviews.flatMap(inputs)
    }
    @MainActor private func fill(_ texts: [String], in window: UIWindow) async {
        let fields = inputs(window).sorted { $0.convert($0.bounds, to: nil).minY < $1.convert($1.bounds, to: nil).minY }
        note("inputs \(fields.map { String(describing: type(of: $0)) })")
        for (field, text) in zip(fields, texts) {
            field.becomeFirstResponder()
            await pause(0.4)
            if let f = field as? UITextField { f.insertText(text); f.sendActions(for: .editingChanged) }
            if let t = field as? UITextView { t.insertText(text); t.delegate?.textViewDidChange?(t) }
            await pause(0.4)
            field.resignFirstResponder()
        }
        window.endEditing(true)
        await pause(0.8)
    }
    @MainActor private func scrolls(_ view: UIView) -> [UIScrollView] {
        var own: [UIScrollView] = []
        if let s = view as? UIScrollView, !(view is UITextView) { own = [s] }
        return own + view.subviews.flatMap(scrolls)
    }
    @MainActor private func pages(_ name: String, in window: UIWindow) async {
        guard let list = scrolls(window).max(by: { $0.contentSize.height < $1.contentSize.height }) else { await shot(name + "-p0"); return }
        var y = -list.adjustedContentInset.top, index = 0
        while index < 9 {
            list.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            list.layoutIfNeeded()
            await pause(0.8)
            await shot("\(name)-p\(index)")
            let end = list.contentSize.height - list.bounds.height + list.adjustedContentInset.bottom
            if y >= end - 1 { break }
            y = min(y + 300, end); index += 1
        }
    }
    @MainActor private func signedIn(_ prefix: String, _ languages: [PadoLanguage], window: UIWindow, phone: Phone) async {
        let goals: [PadoLanguage: String] = [.en: "Ask whether the restaurant is open on Sunday evening.",
                                           .nl: "Vraag of het restaurant zondagavond open is.",
                                           .ko: "일요일 저녁에 식당이 영업하는지 물어봐 주세요."]
        for language in languages {
            phone.changeLanguage(language)
            for _ in 0..<40 where phone.busy { await pause(0.25) }
            let code = language.rawValue
            await show(Home(), pushed: false, in: window, phone: phone, store: Store())
            await shot("\(prefix)home-\(code)")
            await show(RequestForm(kind: .general), pushed: true, in: window, phone: phone, store: Store())
            await fill(["020 123 4567", goals[language] ?? ""], in: window)
            await shot("\(prefix)request-\(code)")
            await show(RequestForm(kind: .book), pushed: true, in: window, phone: phone, store: Store())
            await fill(["020 123 4567", "Alex"], in: window)
            await shot("\(prefix)book-\(code)")
            let store = Store()
            await show(AccountView(), pushed: true, in: window, phone: phone, store: store)
            for _ in 0..<100 where store.products.isEmpty { await pause(0.25) }
            await pause(1)
            note("\(prefix)\(code) store message=[\(store.message)] busy=\(store.busy) products=\(store.products.map { $0.id + " " + $0.displayPrice })")
            await pages("\(prefix)purchase-\(code)", in: window)
        }
    }

    @MainActor func testCapture() async throws {
        let languages: [PadoLanguage] = [.en, .nl, .ko]
        let pass = ProcessInfo.processInfo.environment["PADO_PASS"] ?? ""
        note("start pass=\(pass.isEmpty ? "missing" : "present") origin=\(Phone().origin == nil ? "missing" : "present")")
        let file = try XCTUnwrap(Bundle(for: CaptureTests.self).url(forResource: "Pado", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: file)
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
        if case .verified(let app) = try? await AppTransaction.shared { note("appTransaction verified env=\(app.environment.rawValue)") }
        else { note("appTransaction not verified") }
        let found = await window()
        let window = try XCTUnwrap(found)
        note("window \(window.bounds.size) scale \(window.screen.scale)")
        let phone = Phone()

        // 1. Signed out.
        for language in languages {
            phone.changeLanguage(language)
            await show(AccountView(), pushed: true, in: window, phone: phone, store: Store())
            await pause(3)
            await shot("signin-\(language.rawValue)")
        }

        // 2. Review account. StoreKit Testing stands in for Sandbox.
        CaptureStore.stand = .sandbox
        await phone.authenticate(username: "appreview", password: pass, register: false)
        note("review login error=[\(phone.error)] signedIn=\(phone.signedIn) billing=\(phone.account?.billingEnvironment ?? "nil") canBuy=\(phone.account?.canBuy == true) testBalance=\(phone.account?.testBalance != nil) callsEnabled=\(phone.account?.callsEnabled == true)")
        if phone.account != nil { await signedIn("", languages, window: window, phone: phone) }
        await phone.signOut(delete: false)
        note("review logout signedIn=\(phone.signedIn) error=[\(phone.error)]")

        // 3. An ordinary account, deleted at the end. StoreKit Testing stands in for Production.
        guard !phone.signedIn else { return }
        CaptureStore.stand = .production
        let user = "shots" + String(Int.random(in: 100000...999999))
        await phone.authenticate(username: user, password: UUID().uuidString + UUID().uuidString, register: true, acceptedTerms: true)
        note("customer \(user) error=[\(phone.error)] signedIn=\(phone.signedIn) billing=\(phone.account?.billingEnvironment ?? "nil") canBuy=\(phone.account?.canBuy == true) callsEnabled=\(phone.account?.callsEnabled == true)")
        if phone.account != nil { await signedIn("customer-", languages, window: window, phone: phone) }
        for _ in 0..<40 where phone.busy { await pause(0.25) }
        await phone.signOut(delete: true)
        note("customer \(user) deleted=\(!phone.signedIn) error=[\(phone.error)]")
        XCTAssertFalse(phone.signedIn)
    }
}
