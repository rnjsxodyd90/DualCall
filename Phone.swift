// SPDX-License-Identifier: MIT
import AppKit
import ApplicationServices

// Only act on a single, small Apple call card that shows the requested number.
let owners: Set<String> = ["com.apple.mobilephone", "com.apple.phone", "com.apple.facetime",
    "com.apple.notificationcenterui", "com.apple.usernotificationcenter", "com.apple.incallservice",
    "com.apple.telephonyutilities"]
let callLabels: Set<String> = ["call", "dial", "통화", "전화", "전화 걸기", "bel", "bellen"]
let endLabels: Set<String> = ["end", "end call", "hang up", "종료", "통화 종료", "끊기", "stop", "hang op", "ophangen", "beëindig", "beëindig gesprek"]

func matches(_ text: String, _ target: String) -> Bool {
    let clean = text.filter { !$0.isWhitespace && !"()-‐‑–.\u{200e}\u{200f}".contains($0) }
    let local = "0" + target.dropFirst(3)
    let pattern = "(?<![+0-9])(?:\\" + target + "|" + local + ")(?![0-9])"
    return clean.range(of: pattern, options: .regularExpression) != nil
}
func attr(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
    var result: CFTypeRef?
    AXUIElementCopyAttributeValue(item, key as CFString, &result)
    return result
}
struct Card {
    var nodes = 0, number = false, timer = false, unsafe = false
    var dial: [AXUIElement] = [], end: [AXUIElement] = []
    mutating func scan(_ item: AXUIElement, _ target: String, depth: Int = 0) {
        nodes += 1
        guard nodes <= 90, depth < 16 else { unsafe = true; return }
        let role = attr(item, "AXRole") as? String
        if ["AXTable", "AXOutline", "AXList"].contains(role) { unsafe = true; return }
        let labels = ["AXTitle", "AXDescription", "AXValue"].compactMap { attr(item,$0) as? String }
        for s in labels {
            if matches(s,target) { number = true }
            if s.range(of: #"\b[0-9]{1,2}:[0-5][0-9]\b"#, options: .regularExpression) != nil { timer = true }
        }
        if role == "AXButton" {
            let names = Set(labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
            if !names.isDisjoint(with: callLabels) { dial.append(item) }
            if !names.isDisjoint(with: endLabels) { end.append(item) }
        }
        for child in attr(item,"AXChildren") as? [AXUIElement] ?? [] where !unsafe {
            scan(child,target,depth:depth+1)
        }
    }
}
func cards(_ target: String) -> [Card] {
    var found = [Card]()
    for app in NSWorkspace.shared.runningApplications where owners.contains(app.bundleIdentifier?.lowercased() ?? "") {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.25)
        for window in attr(root,"AXWindows") as? [AXUIElement] ?? [] {
            var card = Card()
            card.scan(window,target)
            if !card.unsafe { found.append(card) }
        }
    }
    return found
}
func fail(_ reason:String) -> Never {
    FileHandle.standardError.write(Data((reason+"\n").utf8)); exit(1)
}
let args = CommandLine.arguments
if args.count == 2 && args[1] == "test" {
    precondition(matches("Call +82 2-1234-5678?", "+82212345678"))
    precondition(matches("020 123 4567", "+31201234567"))
    precondition(!matches("+31 20 123 45678", "+31201234567"))
    precondition(!matches("020 123 4568", "+31201234567"))
    print("Number matching OK"); exit(0)
}
guard AXIsProcessTrusted() else { fail("시스템 설정 > 개인정보 보호 및 보안 > 손쉬운 사용에서 실행 터미널을 허용하세요.") }
guard args.count == 3, args[2].range(of:#"^\+(82|31)[1-9][0-9]{7,9}$"#,options:.regularExpression) != nil else { fail("Invalid target") }
let target = args[2]
let all = cards(target)
let matching = all.filter { $0.number }
let ends = all.flatMap { $0.end }
if args[1] == "check" {
    guard ends.isEmpty && matching.allSatisfy({$0.dial.isEmpty}) else {fail("기존 통화 또는 발신 창을 닫으세요.")}
    exit(0)
}
let live = matching.filter { $0.end.count == 1 }
if args[1] == "end" {
    guard live.count == 1, ends.count == 1, AXUIElementPerformAction(ends[0],"AXPress" as CFString) == .success else {fail("전화 앱에서 종료 여부를 확인하세요.")}
    print("end-requested"); exit(0)
}
if ends.count == 1 && live.count == 1 { print(live[0].timer ? "connected" : "ringing"); exit(0) }
if args[1] == "confirm" && ends.isEmpty {
    let buttons = matching.flatMap { $0.dial }
    if buttons.count == 1 && matching.count == 1 && AXUIElementPerformAction(buttons[0],"AXPress" as CFString) == .success {
        print("pressed"); exit(0)
    }
}
print("unknown")
