# NDBus

[English](../README.md) | **한국어** | [日本語](README.ja.md) | [简体中文](README.zh-Hans.md)

**썬더볼트 브릿지(`bridge0`)** 케이블 하나로 연결된 두 대의 맥 사이에서 초저지연·원음 그대로 사운드를 공유하는 macOS 오픈소스 앱입니다.

외부 라이브러리 없이 Apple 표준 SDK와 C11 코드만으로 만들었으며, 무압축 **32-bit Float Linear PCM**, 최대 192 kHz 샘플레이트 자동 맞춤, 가상 마이크 드라이버, **10개 언어 UI**를 지원합니다.

<p align="center">
  <img src="screenshots/preview-ko.png" alt="NDBus 메뉴 막대 화면" width="460" />
</p>

---

## 주요 기능

- **원격 맥 소리 듣기 (원격 맥 → 메인 맥)**
  - macOS CoreAudio Process Tap(`macOS 14.2` 이상)으로 원격 맥의 시스템 사운드를 캡처해 썬더볼트 브릿지로 무압축 32-bit Float PCM 스트리밍합니다.
  - 볼륨을 **100%**로 두면 샘플 곱셈을 건너뛰는 **원음 패스스루(Bit-Transparent)**로 동작합니다.
  - **44.1 / 48 / 88.2 / 96 / 192 kHz**를 지원하며, 메인 맥 DAC의 샘플레이트에 원격 맥 출력을 자동으로 맞춰 리샘플링을 피합니다.
  - 메인 맥에서 원격 맥 본체 스피커 음소거와 캡처 대상 출력 장치를 원격으로 제어할 수 있습니다.
- **양방향 마이크 공유 (메인 맥 마이크 → 원격 맥 가상 마이크)**
  - 메인 맥의 마이크를 공유 모드로 캡처해 원격 맥의 가상 마이크로 전달합니다(메인 맥의 다른 앱에서도 같은 마이크를 함께 쓸 수 있습니다).
  - C11 CoreAudio HAL 가상 마이크 드라이버(`NDBusMic.driver`, Apple Silicon + Intel 겸용)가 포함되어 있으며, 드라이버를 쓰지 않거나 macOS가 로드를 막을 때는 **BlackHole 2ch**로 자동 전환됩니다.
  - Apple Voice Processing(노이즈·에코 제거)은 기본 OFF(원음)이며 필요할 때만 켤 수 있습니다.
- **설정 없는 썬더볼트 브릿지 자동 연결**
  - 두 맥을 썬더볼트 케이블로 연결하기만 하면 macOS가 기본으로 배정하는 `169.254.x.x` 링크-로컬 주소나 수동 브릿지 IP를 자동 감지해 연결합니다. 절전 후 복귀해도 자동으로 다시 붙습니다.
  - 두 맥이 같은 역할(예: 맥북 두 대 모두 `메인 맥`)로 시작하면 충돌을 감지해 원클릭 역할 전환 버튼을 보여 줍니다.
- **메뉴 막대 앱과 10개 언어 지원**
  - 상단 메뉴 막대에서 원클릭 ON/OFF와 로그인 시 자동 실행(`KeepAlive=false`, 직접 종료하면 다시 켜지지 않음)을 지원합니다.
  - 영어, 한국어, 일본어, 중국어(간체·번체), 스페인어, 독일어, 프랑스어, 포르투갈어(브라질), 러시아어 10개 언어를 지원하며 **고급 설정 → 언어**에서 바로 바꿀 수 있습니다.

---

## 요구 사항

- **macOS 14.2 이상**이 설치된 맥 2대 (Apple Silicon 및 Intel 지원)
- 두 맥을 직접 연결할 **썬더볼트 3 / 4 / 5 케이블**

---

## 빠른 설치

1. 두 맥을 **썬더볼트 3 / 4 / 5 케이블**로 연결합니다. IP를 따로 설정할 필요는 없습니다.
2. GitHub Releases에서 **`NDBus-*.dmg`**를 열고 **`NDBus.app`**을 **`Applications`** 폴더로 끌어다 놓습니다.
3. 양쪽 맥에서 NDBus를 열면 **10개 언어 설치 가이드**가 자동으로 열립니다.
   1. **메인 맥**(소리를 들을 맥) 또는 **원격 맥**(소리를 보낼 맥) 역할을 선택합니다.
   2. 썬더볼트 브릿지 연결 상태를 실시간으로 확인합니다.
   3. 필요한 macOS 권한(**로컬 네트워크**, 메인 맥은 **마이크**, 원격 맥은 **시스템 오디오 녹음**) 설정을 바로 엽니다.
   4. *(원격 맥만)* **NDBus Mic 설치** 버튼을 누릅니다. 가상 마이크 드라이버가 앱 안에 내장되어 있어 터미널이나 외부 프로그램이 필요 없습니다.
4. 메인 맥 메뉴 막대에서 NDBus 스위치를 **ON**으로 켜면 바로 연결됩니다.

> **선택 사항:** `BlackHole 2ch`가 이미 설치되어 있다면 별도 설정 없이 자동으로 대신 인식합니다. 터미널 스크립트 설치를 원하면 `.zip` 안의 `Install.command`를 사용하셔도 됩니다.

제거할 때는 **`Uninstall.command`**를 실행하면 앱, 자동 실행, 드라이버, 설정을 깔끔하게 정리할 수 있습니다.

---

## 소스에서 빌드하기

```bash
# 전체 Swift 테스트 (Core, VirtualMic, App, 10개 언어 검증, 스크립트)
swift test

# C11 HAL 드라이버 하네스 테스트
Drivers/NDBusMic/test-driver.sh

# Universal 앱 + 드라이버 + zip/dmg 릴리스 패키지 생성
Scripts/release.sh --version 1.0.0 --arch universal --output release
```

Developer ID 서명과 Apple 공증 절차는 [RELEASING.md](../RELEASING.md), 보안 모델은 [SECURITY.md](../SECURITY.md)를 참고해 주세요.

---

## 후원 및 라이선스

NDBus는 [MIT 라이선스](../LICENSE)로 공개된 무료 오픈소스입니다. 유료 기능이나 구독 없이 자발적인 후원만으로 운영됩니다.

*고지: BlackHole은 Existential Audio Inc.의 상표입니다. NDBus는 BlackHole을 포함하거나 링크·재배포하지 않으며, 사용자가 직접 설치한 `BlackHole 2ch`([existential.audio/blackhole](https://existential.audio/blackhole/))가 있을 때만 호환 대안으로 감지합니다.*
