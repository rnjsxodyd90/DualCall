#!/bin/zsh
set -eu
cd "${0:A:h}"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
command -v node >/dev/null || { echo 'Node.js 22.12 이상이 필요합니다.'; exit 1; }
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
npm ci --no-audit --no-fund
node tts-setup.mjs
if ! command -v sox >/dev/null; then brew install sox; fi
echo '키보드 입력과 로컬 음성 출력 준비 완료.'
if [[ ${1:-} == --auto ]]; then
  swiftc Phone.swift -o .dualcall-phone
  ./.dualcall-phone test
  brew install --cask blackhole-2ch blackhole-16ch
  answer=y
elif [[ ${1:-} == --twilio ]]; then
  answer=y
else
  read 'answer?마이크 입력도 설치할까요? Homebrew로 sox, whisper.cpp 및 Whisper 모델(약 488MB) 설치: y / 생략: Enter > ' || exit 0
fi
[[ $answer == y ]] || exit 0
if ! command -v whisper-cli >/dev/null; then brew install whisper.cpp; fi
prefix=$(brew --prefix)
if /usr/bin/clang++ -O2 -std=c++17 -I"$prefix/include" whisper-worker.cpp -L"$prefix/lib" -lwhisper -lggml -o "$d/worker"; then
  mv "$d/worker" .whisper-worker
else
  echo '상주 모델 컴파일 실패. whisper-cli를 사용합니다.'
fi
if [[ -f ggml-small.bin && $(shasum -a 256 ggml-small.bin | cut -d' ' -f1) == 1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b ]]; then
  echo 'Whisper 모델 검증 완료.'; exit 0
fi
curl -fL 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.bin' -o "$d/model"
[[ "$(shasum -a 256 "$d/model" | cut -d' ' -f1)" = '1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b' ]] || { echo '모델 검증 실패'; exit 1; }
mv "$d/model" ggml-small.bin
echo '마이크 모드 준비 완료.'
