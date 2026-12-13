#!/bin/zsh
set -eu
cd "${0:A:h}"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
command -v node >/dev/null || { echo 'Node.js 22 이상이 필요합니다.'; exit 1; }
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
curl -fLSs 'https://registry.npmjs.org/espeak-ng/-/espeak-ng-1.0.2.tgz' -o "$d/voice.tgz"
[[ "$(openssl dgst -sha512 -binary "$d/voice.tgz" | openssl base64 -A)" = 'Xe4YC7d/+O06zYpsqrJ3LpbETdL/IO8JrnAmWcQEMoRFmMLWU+2y2HnpEkOCnqZfb40MBDVyP4ppfusKdWbPcQ==' ]] || { echo '음성 엔진 검증 실패'; exit 1; }
tar xzf "$d/voice.tgz" package/dist/espeak-ng.js package/dist/espeak-ng.wasm package/package.json
echo '키보드 입력과 음성 출력 준비 완료.'
if [[ ${1:-} == --auto ]]; then
  swiftc Phone.swift -o .dualcall-phone
  ./.dualcall-phone test
  brew install --cask blackhole-2ch blackhole-16ch
  answer=y
else
  read 'answer?마이크 입력도 설치할까요? Homebrew로 sox, whisper.cpp 및 Whisper 모델(약 488MB) 설치: y / 생략: Enter > ' || exit 0
fi
[[ $answer == y ]] || exit 0
brew install sox whisper.cpp
if [[ -f ggml-small.bin && $(shasum -a 256 ggml-small.bin | cut -d' ' -f1) == 1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b ]]; then
  echo 'Whisper 모델 검증 완료.'; exit 0
fi
curl -fL 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.bin' -o "$d/model"
[[ "$(shasum -a 256 "$d/model" | cut -d' ' -f1)" = '1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b' ]] || { echo '모델 검증 실패'; exit 1; }
mv "$d/model" ggml-small.bin
echo '마이크 모드 준비 완료.'
