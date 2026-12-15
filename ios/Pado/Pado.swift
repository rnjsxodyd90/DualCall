#if DEBUG
import StoreKit
#endif
import SwiftUI
import UniformTypeIdentifiers

@main struct PadoApp: App {
    #if DEBUG
    @StateObject private var billing = Billing()
    #endif
    var body: some Scene {
        WindowGroup {
            Home().tint(.primary)
                #if DEBUG
                .environmentObject(billing)
                .task { await billing.load() }
                .task {
                    guard billing.allowed else { return }
                    for await result in Transaction.updates { await billing.accept(result) }
                }
                #endif
        }
    }
}

struct Home: View {
    #if DEBUG
    @EnvironmentObject var billing: Billing
    #endif
    var body: some View {
        NavigationStack {
            List {
                #if DEBUG
                Section {
                    NavigationLink { PlansView() } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("테스트 제공량 · \(billing.current?.title ?? "첫 이용")").font(.subheadline).foregroundStyle(.secondary)
                            Text("\(billing.included + billing.extra)분").font(.largeTitle.monospacedDigit())
                            HStack(spacing: 3) {
                                ForEach(0..<billing.included, id: \.self) { _ in
                                    Capsule().fill(Color(red: 0.11, green: 0.37, blue: 0.75)).frame(height: 7)
                                }
                            }.accessibilityHidden(true)
                            Text("기본 \(billing.included)분  ·  추가 \(billing.extra)분  ·  요금 보기").font(.footnote)
                        }.padding(.vertical, 8)
                    }
                }
                #endif
                Section("무엇을 맡길까요?") {
                    NavigationLink { RequestForm(booking: true) } label: { row("fork.knife", "식당 예약", "예약 날짜와 인원을 입력해 요청서 만들기") }
                    NavigationLink { Shopping() } label: { row("magnifyingglass", "상품 찾기", "bol.com과 Apple Store에서 검색하기") }
                    NavigationLink { RequestForm(booking: false) } label: { row("arrow.uturn.backward", "환불 요청", "주문 번호와 환불 사유로 요청서 만들기") }
                }
                Section("현재 사용 방식") {
                    Text("iPhone에서는 전화를 걸지 않아요. AI 통화에는 Pado를 별도로 설정한 Mac이 필요해요. Mac으로 요청서를 옮긴 뒤 발신을 승인하세요.").font(.subheadline)
                    NavigationLink("개인정보 처리 방식") { PrivacyView() }
                }
            }.navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .principal) { Label("파도 Pado", systemImage: "water.waves").labelStyle(.titleAndIcon).font(.headline) } }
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
    @Published var number = ""
    @Published var party = 2
    @Published var name = ""
    @Published var date = Date().addingTimeInterval(86400)
    @Published var order = ""
    @Published var reason = "damaged"
    @Published var export: RequestDocument?
    @Published var saving = false
    @Published var status = ""
}

struct RequestForm: View {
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
    func document() throws -> RequestDocument {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = "yyyy-MM-dd"
        let day = f.string(from: draft.date); f.dateFormat = "HH:mm"
        var fields = ["version":"1", "mode":draft.mode, "number":clean, "kind":booking ? "book":"refund"]
        fields.merge(booking ? ["date":day,"time":f.string(from: draft.date),"party":String(draft.party),"name":draft.name] : ["order":draft.order,"reason":draft.reason]) { a, _ in a }
        return RequestDocument(data: try JSONEncoder().encode(fields))
    }
    var body: some View {
        Form {
            Section("전화할 곳") {
                Picker("국가", selection: $draft.mode) { Text("네덜란드").tag("NL"); Text("한국").tag("KR") }.pickerStyle(.segmented)
                TextField("일반 전화번호 또는 휴대전화", text: $draft.number).keyboardType(.phonePad)
            }
            if booking {
                Section(draft.mode == "NL" ? "암스테르담 현지 시각" : "서울 현지 시각") {
                    DatePicker("날짜와 시간", selection: $draft.date, in: Date()...).environment(\.timeZone, zone)
                    Stepper("\(draft.party)명", value: $draft.party, in: 1...20)
                    TextField("예약자 이름", text: $draft.name)
                }
            } else {
                Section("주문 정보") {
                    TextField("주문 번호", text: $draft.order).autocorrectionDisabled().textInputAutocapitalization(.never)
                    Picker("사유", selection: $draft.reason) {
                        Text("상품 파손").tag("damaged"); Text("미배송").tag("missing")
                        Text("오배송").tag("wrong"); Text("반품 완료").tag("returned")
                    }
                    Text("카드 번호와 인증번호는 입력하지 마세요.").font(.footnote)
                }
            }
            Section("승인 범위") {
                Text(booking ? "보증금과 위약금이 없을 때만 지정한 시간으로 예약을 요청해요." : "첫 문의에 주문 번호를 알려줘요. 수수료 없이 원래 결제수단으로 전액 환불만 요청해요.")
                Text("요청서에는 전화번호와 입력한 정보가 평문으로 들어갑니다. 본인만 접근하는 위치에 저장하세요. 저장해도 발신하지 않아요.").foregroundStyle(.secondary)
                Button("Mac용 요청서 저장") {
                    do { draft.export = try document(); draft.saving = true } catch { draft.status = "요청서를 만들지 못했습니다." }
                }.disabled(!valid)
                if !valid { Text("번호와 필수 항목을 확인하세요. 특수번호와 내선은 지원하지 않아요.").foregroundStyle(.secondary) }
                if !draft.status.isEmpty { Text(draft.status) }
            }.font(.subheadline)
        }.navigationTitle(booking ? "식당 예약" : "환불 요청").navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $draft.saving, document: draft.export, contentType: .json, defaultFilename: "Pado-\(draft.mode)") { result in
            switch result { case .success: draft.status = "저장했어요. Mac에서 발신 전에 다시 확인하세요."
            case .failure: draft.status = "요청서 저장을 완료하지 못했습니다." }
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
    @StateObject private var draft = ShoppingDraft()
    var url: URL? {
        let text = draft.term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.range(of: #"^[\p{L}\p{N}][\p{L}\p{M}\p{N} .+-]{0,79}$"#, options: .regularExpression) != nil,
              text.range(of: #"(?:\d[ .-]*){7}"#, options: .regularExpression) == nil,
              let q = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return URL(string: draft.store == "BOL" ? "https://www.bol.com/nl/nl/s/?searchtext=\(q)" : "https://www.apple.com/\(draft.store)/search/\(q)?src=aos&tab=accessories")
    }
    var body: some View {
        Form {
            Section("검색할 곳") {
                Picker("쇼핑몰", selection: $draft.store) { Text("bol.com").tag("BOL"); Text("Apple NL").tag("nl"); Text("Apple KR").tag("kr") }.pickerStyle(.segmented)
                TextField("상품명", text: $draft.term).autocorrectionDisabled()
            }
            Section {
                Text("상품명만 입력하세요. 검색하면 선택한 사이트에 검색어를 보내고 브라우저에서 결과를 열어요. 결제하지 않아요.")
                if let url { Link("검색 결과 열기", destination: url) }
            }
        }.navigationTitle("상품 찾기")
    }
}

struct PrivacyView: View {
    var body: some View {
        List {
            Section("iPhone") { Text("전화 요청은 직접 저장하기 전까지 메모리에만 있어요. iCloud에 저장하면 다른 기기에 동기화될 수 있어요. 사용한 파일은 직접 삭제하세요.") }
            Section("상품 검색") { Text("선택한 매장의 웹사이트에서 검색 결과가 열립니다. 검색어는 해당 매장에 전달됩니다. Pado는 검색 결과를 읽거나 저장하지 않습니다.") }
            Section("Mac에서 발신을 승인하면") { Text("Twilio와 LiveKit이 통화 음성을 전달하고 Deepgram이 상대 음성을 텍스트로 바꿔요. Mac의 Qwen이 답변과 번역을 처리합니다. ElevenLabs를 선택한 경우 읽을 문장도 전송합니다.") }
            Section("통화 중") { Text("AI임을 먼저 알립니다. 예약과 환불 요청은 Mac에서 별도 승인합니다. 대화는 터미널 기록에 남을 수 있습니다.") }
            Section {
                Link("개인정보처리방침", destination: URL(string: "https://rnjsxodyd90.github.io/DualCall/privacy.html")!)
                Link("도움말 및 문의", destination: URL(string: "https://rnjsxodyd90.github.io/DualCall/")!)
            }
        }.navigationTitle("개인정보 처리 방식").navigationBarTitleDisplayMode(.inline)
    }
}
