# DualCall

Use a local Ollama model to make a Korean or Dutch inquiry on macOS. Manual mode uses a speakerphone. **Experimental auto mode** requests one cellular call through your iPhone, then runs the conversation without per-turn approval. No Twilio or Telnyx account. Carrier charges still apply.

## 자동 전화 (실험 기능)

1. Mac에 Node.js 22 이상, Ollama와 로컬 모델, Homebrew, Xcode 명령줄 도구가 필요합니다. iPhone에서 **설정 → 앱 → 전화 → 다른 기기에서의 통화**에 Mac을 허용하세요. 같은 Apple 계정과 Wi-Fi를 사용하고 Mac의 FaceTime에서 iPhone 통화를 켜세요. `tel:` 링크의 기본 앱은 Apple 전화 또는 FaceTime이어야 합니다.
2. Orca 워크트리 터미널에서 `./Setup.command --auto`를 실행하세요. Swift 제어기를 빌드하고 BlackHole 두 장치, SoX, whisper.cpp, Whisper 모델과 eSpeak NG를 설치합니다. 관리자 승인을 요청할 수 있습니다. 설치 후 Mac을 재시동하세요.
3. **시스템 설정 → 개인정보 보호 및 보안**에서 실행한 터미널 앱(Orca 또는 Terminal)에 손쉬운 사용과 마이크를 허용하세요. FaceTime의 오디오 메뉴에서 **마이크는 BlackHole 2ch**, **출력은 BlackHole 16ch**로 지정하세요. Mac 전체의 기본 장치를 변경하지 마세요. 다른 통화와 오디오 앱은 닫으세요.
4. `./KR.command --check`로 장치와 권한을, `./KR.command --test`로 로컬 모델을 검사하세요. 둘 다 발신하지 않습니다. `--check`는 가상 장치에서 0.25초를 읽고 무음을 출력합니다. 전화 앱 내부의 장치 선택은 검사하지 못합니다.
5. **iPhone 기본 음성 회선과 요금을 직접 확인**하세요. `./KR.command --auto` 또는 `./NL.command --auto`를 실행하세요. 수신 번호와 목적을 입력하세요. 화면에 나온 번호와 첫 질문을 확인한 후 `CALL +국가번호…`를 그대로 입력하면 한 번 발신합니다. KR/NL은 언어와 수신 번호 형식만 선택하며 발신 SIM은 바꾸지 않습니다.
6. AI가 자신을 소개하고 음성 인식 동의를 요청합니다. 첫 답변도 로컬에서 인식합니다. 명확한 동의가 있어야 문의를 시작합니다. 통화 창을 계속 보세요. **Ctrl+C**로 중단하고 실제로 끊겼는지 확인하세요. 통화 후 FaceTime 마이크와 출력을 원래대로 돌리세요.

모의 통화로 시험했습니다. 실제 발신·종료와 양방향 오디오는 확인하지 않았습니다. 처음에는 동의한 지인과 시험하세요. 통화 창에 이름만 표시되거나 버튼, 번호, 타이머가 보이지 않으면 자동화가 멈출 수 있습니다. 발신 확인 창이나 통화가 남으면 직접 닫으세요. ARS, 내선, 예약 확정, 결제, 본인 인증에는 사용하지 마세요. AI 답변이 틀릴 수 있고 통화 내용이 터미널에 표시됩니다.

## Automatic mode (experimental)

Enable iPhone calls on your Mac. Use Apple Phone or FaceTime for `tel:` links. Run `./Setup.command --auto` with Homebrew and the Xcode command line tools installed. Restart the Mac. Allow Accessibility and Microphone access for the terminal host. In FaceTime, select **BlackHole 2ch for the microphone** and **BlackHole 16ch for output**. Keep the system defaults unchanged. Restore the FaceTime devices after use.

```sh
./NL.command --check  # Device probe only. No call.
./NL.command --test   # Local model and voice test. No call.
./NL.command --auto   # Use KR instead of NL for Korea.
```

Check the iPhone voice line first. Enter a destination and a goal. Type the exact `CALL +…` prompt to authorize one dial request and automated speech. The program does not select or verify the SIM. Keep the call window visible. It must expose the number, end button and timer. macOS may still ask for confirmation. A contact name alone is not enough. The assistant discloses AI use, transcribes the consent response locally and waits for a clear yes before asking questions. Use only where permitted. Do not share sensitive information.

Stay present. Press Ctrl+C to stop. Audio processing may delay cancellation. The program attempts to end the matching call. Verify that the call ended and dismiss any pending prompt. The loop checks a five-minute deadline and allows up to ten question turns. These are not carrier time limits. No automatic retries. Live calls, audio routing and hang-up remain unverified. Run `node --test auto.test.mjs` for simulated calls or `./.dualcall-phone test` for number matching.

## Manual mode
Start [Ollama](https://ollama.com/) with a local model. Install Node.js 22 or later. Run these commands in the repository folder:

```sh
./Setup.command              # Press Enter for keyboard input, or y for microphone support.
export CALL_MODEL='qwen3.8:27b'  # Replace with an installed model from `ollama list`.
./KR.command --test          # Silent test: generate text and synthesize audio.
./NL.command --test
./KR.command                 # Korean. Use ./NL.command for Dutch.
```

The prompts are in Korean. Enter a goal, confirm the line with `KR` or `NL`, then place the call yourself. Use speakerphone near the Mac. Tell the other person that you use AI. Get consent before you enable `mic`. Review each reply and enter `y` to play it. Stop with Ctrl+C and hang up on your phone.

Setup downloads eSpeak NG. Optional microphone input requires Homebrew, SoX, whisper.cpp and a 488 MB model. The app sends text to Ollama on localhost. Use a local model, not a cloud model. The terminal displays dialogue. Avoid sensitive data. Your carrier may charge for calls or roaming.

## 수동 모드

발신, SIM 선택, 통화 종료는 직접 합니다. 이 도구는 통신사에 연결하지 않으며 SIM을 감지하거나 바꿀 수 없습니다. Twilio, Telnyx 및 AI API 키가 필요 없습니다. 통신사 요금은 별도입니다.

1. 압축을 풉니다. Mac에서 Node.js 22 이상과 Ollama를 실행할 수 있어야 합니다. 기본 모델은 설치된 qwen3.8:27b입니다.
2. Setup.command를 실행합니다. eSpeak NG를 내려받고 검증합니다. 상대방 말을 직접 입력할 경우 Enter를 누릅니다. 마이크를 쓰려면 y를 입력합니다. Homebrew로 sox와 whisper.cpp를 설치하고 다국어 모델 약 488 MB를 받습니다. 첫 실행 시 터미널에 마이크 권한이 필요합니다.
3. KR.command(한국어) 또는 NL.command(네덜란드어)를 실행합니다. 문의할 내용을 한국어로 입력합니다. 예: “내일 몇 시에 문을 여는지 물어봐.”
4. iPhone에서 발신할 SIM을 확인합니다. Mac 터미널에 KR 또는 NL을 입력합니다. 이 확인은 실제 SIM 상태를 검사하지 않습니다. 한국 회선을 해외에서 쓰면 로밍 요금이 나올 수 있습니다.
5. 휴대폰에서 직접 전화합니다. 스피커폰을 켜고 Mac 옆에 놓습니다. Mac의 소리가 휴대폰 마이크로 전달됩니다. 이어폰으로는 작동하지 않습니다. 상대에게 AI 사용을 알리고 동의를 받은 후에만 mic 모드를 사용합니다. 키보드 모드에서는 상대 말을 직접 입력합니다.
6. 매번 문장을 검토하고 y를 입력하면 Mac에서 소리가 납니다. 마이크 모드는 재생 후 최대 20초간 듣습니다. 중간에 끼어드는 말은 놓칠 수 있습니다. 응답이나 금액이 틀리면 직접 이어받습니다. Ctrl+C로 도구를 멈춘 뒤 휴대폰에서 통화를 종료합니다.

주민번호, 금융정보, 진료내역은 넣지 마세요. 대화는 터미널에 표시됩니다. 음성 합성 파일은 재생 후 삭제합니다. 설치 시 외부 다운로드가 발생합니다. 기본 대화 모델은 localhost의 Ollama입니다. 다른 로컬 모델 사용 예: `CALL_MODEL=my-model ./KR.command`. 클라우드 모델은 사용하지 마세요.

무음 검사: 이 폴더에서 `./KR.command --test`와 `./NL.command --test`를 실행합니다. 발신 없이 로컬 답변과 WAV 데이터 생성을 검사합니다. 실제 통화, 발음, 마이크 인식률은 검사하지 않습니다.

앱 소스: MIT. 별도 설치: eSpeak NG JS 1.0.2 (GPL-3.0-or-later, https://github.com/ianmarmour/espeak-ng.js), whisper.cpp (https://github.com/ggml-org/whisper.cpp), SoX, Ollama. 모델과 각 도구는 해당 라이선스를 따릅니다.
