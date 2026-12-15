# DualCall

Make a Korean or Dutch inquiry on a Mac using an iPhone line. DualCall runs speech recognition, speech synthesis and the default language model locally. No LiveKit Cloud, Twilio, Telnyx or paid AI key is required. Carrier charges, roaming, hardware and electricity are separate.

**Experimental.** The automated tests use simulated calls and synthetic audio, not a live cellular call. Stay with the call. Check the recipient, SIM and cost yourself. Do not use this for emergencies, credentials, medical details, purchases or binding decisions.

## 시작하기

Mac에 Node.js 22.12 이상, Homebrew, Xcode 명령줄 도구, Ollama와 로컬 모델이 필요합니다. `ollama list`로 설치된 모델 이름을 확인하세요. 기본값은 `qwen3.8:27b`입니다. 자동 통화는 macOS 26의 전화 앱과 iPhone 통화 연동을 기준으로 만들었습니다.

```sh
./Setup.command --auto    # 최초 설치. 관리자 권한과 재시동이 필요할 수 있습니다.
./KR.command --test       # 발신 없이 로컬 Qwen과 한국어 음성 합성 확인
./NL.command --test       # 네덜란드어 확인
node smoke.mjs            # 스피커와 마이크를 열지 않고 합성 → Silero → Whisper 확인
```

1. iPhone에서 설정 → 앱 → 전화 → 다른 기기에서의 통화를 켜고 Mac을 허용하세요. 같은 Apple 계정과 Wi-Fi를 쓰세요. Mac의 FaceTime에서 iPhone 통화를 켜세요. `tel:` 링크에 Apple 전화 또는 FaceTime을 사용하세요.
2. Mac 시스템 설정 → 개인정보 보호 및 보안에서 실행 앱(Orca 또는 Terminal)에 손쉬운 사용과 마이크 권한을 주세요. FaceTime 오디오 설정에서 **마이크는 BlackHole 2ch**, **출력은 BlackHole 16ch**로 선택하세요. Mac 전체의 기본 장치를 변경하지 마세요. 다른 통화와 오디오 앱을 닫으세요.
3. `./KR.command --check`로 검사하세요. 발신하지 않습니다. 가상 입력에서 0.25초를 읽고 무음을 출력합니다. 전화 앱의 실제 장치 선택은 검사하지 못합니다.
4. iPhone 기본 음성 회선과 요금을 확인하세요. `./KR.command --auto` 또는 `./NL.command --auto`를 실행하세요. KR과 NL은 언어와 수신 번호 형식을 결정합니다. SIM은 바꾸지 않습니다.
5. 번호와 문의 목적을 입력하세요. 화면에 나온 번호와 첫 질문을 확인하고 `CALL +…`를 그대로 입력해야 한 번 발신합니다. 자동화가 번호, 종료 버튼, 통화 시간을 확인하지 못하면 중단됩니다. 연락처 이름만 표시되거나 다른 언어의 통화 창을 쓰면 실패할 수 있습니다. 자동 재발신하지 않습니다.
6. AI가 자신을 소개하고 음성 인식에 동의하는지 묻습니다. 첫 답도 로컬에서 인식합니다. 명확한 동의가 있어야 문의를 시작합니다. 통화 중에는 입력을 계속 들으며, 상대가 말을 시작하면 재생과 진행 중인 응답을 취소합니다. 첫 고지는 중단하지 않습니다. ARS와 내선은 지원하지 않습니다.
7. **Ctrl+C**로 중단할 수 있습니다. 종료 버튼을 누르지 못하면 직접 끊으세요. 발신 창도 닫으세요. 통화 후 FaceTime 오디오를 복원하세요. 터미널에서 한국어 요약과 후속 조치를 확인하세요. 추정이 섞일 수 있습니다. 완료 표시는 예약이나 실제 거래가 성립했다는 뜻이 아닙니다.

수동 모드는 `./Setup.command` 후 `./KR.command` 또는 `./NL.command`로 시작합니다. 휴대폰에서 직접 걸고 스피커폰을 켜세요. 문장마다 `y`로 승인합니다. `--text`는 상대방의 말을 키보드로 입력합니다. 상대의 동의를 받고 사용하세요. 자동 끼어들기는 `--auto` 전용입니다.

## 모델 선택 / Model settings

설정 파일 없이도 로컬 Qwen으로 실행됩니다. 설정이 필요하면 `cp -n .env.example .env` 후 `.env`를 편집하세요. 환경 변수가 파일보다 우선합니다. `.env`는 Git에서 제외됩니다. 실제 키를 예시 파일에 넣지 마세요. 다른 로컬 Ollama 모델은 `CALL_MODEL=your-model ./NL.command --auto`로 고를 수 있습니다.

- `CALL_PROVIDER=ollama`: local `/api/chat`. Default. Use a downloaded model and disable Ollama cloud features for offline use.
- `CALL_PROVIDER=astra`: OpenAI Responses API. Set `OPENAI_API_KEY` and the exact `CALL_MODEL` ID available to your API account. A chat subscription does not provide API access.
- `CALL_PROVIDER=claude`: Anthropic Messages API. Set `ANTHROPIC_API_KEY` and `CALL_MODEL`.
- `CALL_PROVIDER=tokenfactory`: Nebius Token Factory. Set `NEBIUS_API_KEY` and the current `CALL_MODEL` ID.
- `CALL_PROVIDER=openai-compatible`: set `CALL_BASE_URL` including the API prefix (e.g. `http://127.0.0.1:8080/v1`), `CALL_MODEL` and optional `CALL_API_KEY`. Only use a trusted loopback service. It can forward data independently.

외부 모델은 `CALL_ALLOW_CLOUD=1`과 실행 시 `CLOUD` 확인이 모두 필요합니다. 발신 전에 첫 질문을 생성할 때도 비용이 발생할 수 있습니다. 목적과 최근 대화 **텍스트**가 제공사로 전송됩니다. 통화 음성은 LLM 업체로 보내지 않습니다. 외부 모델로 자동 전환하지 않습니다. 통화 후 요약은 로컬 `qwen3.8:27b`만 사용합니다. 요약 모델이 없거나 실패하면 화면의 대화를 직접 확인하세요. 통화 내용이 터미널 기록에 남을 수 있습니다. `--test`와 `--check`는 유료 모델을 사용하지 않습니다.

## How it works

- LiveKit Agents provides the local VAD stream and chat context. The app controls the call through Apple's `tel:` handler and Accessibility. It does not join a LiveKit room. BlackHole routes audio. SoX captures continuously during dialogue.
- Silero processes 16 kHz mono frames in 32 ms blocks. The onset setting is 96 ms and the silence setting is 416 ms. These are thresholds, not latency measurements. Whisper shows periodic partial text for long speech and decodes each completed utterance. Only final text goes into the conversation. The private worker loads the model once and runs on the Mac GPU (Metal); if Metal is not available it restarts on the CPU. Measured on an M5 Pro: about 60 ms per sentence on the GPU, about 420 ms on the CPU. The slower `whisper-cli` is a fallback.
- Supertonic 3 runs in a worker. The app prepares the disclosure and first question before dialing. Later replies use whole-sentence synthesis. An interruption invalidates any stale answer and stops playback. A new line is included in history only after playback finishes.
- When the other person gives a time, date, price or number, the AI repeats it back once and asks if it is correct. This catches speech-recognition errors such as "negen uur" heard as 19:00.
- Automatic mode stops on unclear consent, refusal, loss of call state, inactivity, or the turn/time limits (10 turns, 5 minutes including dialing). A hang-up request does not guarantee disconnection. Verify in Phone.
- Use `npm test` for mock routing, cancellation and synthetic audio tests. Some model tests skip if assets are missing. Run `node smoke.mjs --save` to save synthetic samples, not call recordings. The CLI has Korean prompts. The app uses your iPhone default voice line. Use `./NL.command --check` before `./NL.command --auto`.

## Licenses

DualCall source: MIT. Dependencies and model weights have separate terms. The installer downloads [Supertonic 3](https://huggingface.co/Supertone/supertonic-3) under [OpenRAIL-M](https://huggingface.co/Supertone/supertonic-3/blob/main/LICENSE) with use restrictions. Keep the synthetic voice disclosure. Weights are not redistributed. See [whisper.cpp](https://github.com/ggml-org/whisper.cpp), [LiveKit Agents](https://github.com/livekit/agents-js), [BlackHole](https://github.com/ExistentialAudio/BlackHole) and [Silero VAD](https://github.com/snakers4/silero-vad) for their licenses.
