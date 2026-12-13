# DualCall

A macOS speakerphone assistant for Korean and Dutch calls. You choose the SIM, dial on your phone, and approve each sentence before playback. DualCall does not dial or switch lines.

## Quick start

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

## DualCall | Mac용 스피커폰 통화 보조 도구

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
