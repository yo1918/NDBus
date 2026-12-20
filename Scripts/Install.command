#!/bin/bash
# NDBus one-click installer (double-click in Finder or run from Terminal).
#   1) Copies NDBus.app to /Applications (verifies code signature, atomic swap with rollback)
#   2) Optionally installs NDBusMic.driver on the Remote Mac
#   3) Registers LaunchAgent (RunAtLoad=true, KeepAlive=false)
#   4) Opens NDBus and displays permission guidance
#
# Options:
#   --dry-run                  Print actions without changing anything
#   --driver yes|no|ask        Install virtual mic driver (default: ask)
#   --login auto|yes|no        Launch at Login registration (default: auto)
#   --no-open                  Do not open the app after installing
#   --no-quit-running          Do not quit a running NDBus instance first
#   --no-launchctl             Do not bootstrap launchd immediately (applies next login)
#   --app <path>               Source NDBus.app path
#   --applications-dir <dir>   Target Applications folder (default: /Applications)
#   --launch-agents-dir <dir>  Target LaunchAgents folder (default: ~/Library/LaunchAgents)
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DRY_RUN=0
DRIVER_MODE=ask
LOGIN_MODE=auto
OPEN_APP=1
QUIT_RUNNING=1
USE_LAUNCHCTL=1
APP_SRC=""
APPS_DIR="/Applications"
AGENTS_DIR="$HOME/Library/LaunchAgents"
DEFAULT_AGENTS_DIR="$HOME/Library/LaunchAgents"
LABEL="com.ndbus.app"

detect_korean() {
    if [[ -n "${NDBUS_LANG:-}" ]]; then
        [[ "$NDBUS_LANG" == ko* ]]
        return
    fi
    if [[ "${LC_ALL:-${LANG:-}}" == ko* ]]; then
        return 0
    fi
    local first_lang
    first_lang="$(defaults read -g AppleLanguages 2>/dev/null | sed -n '2p' | tr -d ' ",' || true)"
    [[ "$first_lang" == ko* ]]
}

IS_KO=0
if detect_korean; then IS_KO=1; fi

msg() {
    if [[ "$IS_KO" == 1 ]]; then printf '%s' "$2"; else printf '%s' "$1"; fi
}

need_value() {
    if [[ $# -lt 2 || -z "$2" ]]; then
        if [[ "$IS_KO" == 1 ]]; then echo "$1 옵션에는 값이 필요합니다." >&2
        else echo "Option $1 requires a value." >&2; fi
        exit 2
    fi
}
absolute() { case "$1" in /*) printf '%s' "$1" ;; *) printf '%s/%s' "$PWD" "${1#./}" ;; esac; }

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        --driver) need_value "$@"; DRIVER_MODE="$2"; shift 2 ;;
        --login) need_value "$@"; LOGIN_MODE="$2"; shift 2 ;;
        --no-open) OPEN_APP=0; shift ;;
        --no-quit-running) QUIT_RUNNING=0; shift ;;
        --no-launchctl) USE_LAUNCHCTL=0; shift ;;
        --app) need_value "$@"; APP_SRC="$(absolute "$2")"; shift 2 ;;
        --applications-dir) need_value "$@"; APPS_DIR="$(absolute "$2")"; shift 2 ;;
        --launch-agents-dir) need_value "$@"; AGENTS_DIR="$(absolute "$2")"; shift 2 ;;
        -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done
[[ "$DRIVER_MODE" == yes || "$DRIVER_MODE" == no || "$DRIVER_MODE" == ask ]] || { echo "--driver must be yes, no, or ask." >&2; exit 2; }
[[ "$LOGIN_MODE" == auto || "$LOGIN_MODE" == yes || "$LOGIN_MODE" == no ]] || { echo "--login must be auto, yes, or no." >&2; exit 2; }

say() { echo "$*"; }
run() {
    if [[ "$DRY_RUN" == 1 ]]; then echo "  [dry-run] $*"; return 0; fi
    "$@"
}
xml_escape() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }
to_trash() {
    [[ -e "$1" ]] || return 0
    /usr/bin/trash "$1" >/dev/null 2>&1 || mv "$1" "$HOME/.Trash/$(basename "$1").$$.$RANDOM"
}
pause_end() {
    if [[ "$DRY_RUN" == 0 && -t 0 && "$OPEN_APP" == 1 ]]; then
        echo
        read -r -n 1 -p "$(msg "Press any key to close this window." "아무 키나 누르면 창을 닫습니다.")" _
        echo
    fi
    return 0
}
fail() {
    echo "$(msg "Installation failed:" "설치하지 못했습니다:") $*" >&2
    pause_end
    exit 1
}

if [[ -z "$APP_SRC" ]]; then
    for candidate in "$SCRIPT_DIR/NDBus.app" "$SCRIPT_DIR/../dist/NDBus.app"; do
        [[ -d "$candidate" ]] && { APP_SRC="$candidate"; break; }
    done
fi
[[ -n "$APP_SRC" && -d "$APP_SRC" ]] || fail "$(msg \
    "Could not find NDBus.app. Keep it in the same folder or build it first with Scripts/build-app.sh." \
    "NDBus.app을 찾지 못했습니다. 이 파일과 같은 폴더에 두거나 Scripts/build-app.sh로 먼저 빌드해 주세요.")"

APP_DST="$APPS_DIR/NDBus.app"
PLIST="$AGENTS_DIR/$LABEL.plist"
HAD_APP=0; [[ -e "$APP_DST" ]] && HAD_APP=1

say "$(msg "Starting NDBus installation." "NDBus 설치를 시작합니다.")"
[[ "$DRY_RUN" == 1 ]] && say "$(msg "(dry-run: no files will be modified)" "(드라이런: 실제로 아무것도 바꾸지 않습니다)")"

# 1) Copy App
say "1/4 $(msg "Copy app:" "앱 복사:") $APP_SRC -> $APP_DST"
if [[ "$DRY_RUN" == 0 && "$QUIT_RUNNING" == 1 ]] && pgrep -x NDBus >/dev/null 2>&1; then
    say "    $(msg "Quitting running NDBus..." "실행 중인 NDBus를 종료합니다...")"
    osascript -e "tell application id \"$LABEL\" to quit" >/dev/null 2>&1 || true
    sleep 2
fi
run mkdir -p "$APPS_DIR" || fail "$(msg "Could not create $APPS_DIR." "$APPS_DIR 폴더를 만들 수 없습니다.")"
STAGE="$APPS_DIR/.NDBus.app.new.$$"
BACKUP="$APPS_DIR/.NDBus.app.old.$$"
if [[ "$DRY_RUN" == 1 ]]; then
    echo "  [dry-run] verify signature -> copy to $STAGE -> verify again -> atomic swap (rollback on failure)"
else
    codesign --verify --deep --strict "$APP_SRC" >/dev/null 2>&1 \
        || fail "$(msg "Source app signature is invalid. Rebuild with Scripts/build-app.sh." "원본 앱의 서명이 올바르지 않습니다. Scripts/build-app.sh로 다시 빌드해 주세요.")"
    to_trash "$STAGE"
    ditto "$APP_SRC" "$STAGE" || { to_trash "$STAGE"; fail "$(msg "Could not copy app. Try running with sudo if permissions are needed." "앱을 복사하지 못했습니다. 권한이 필요하면 터미널에서 sudo로 실행해 주세요.");"; }
    xattr -dr com.apple.quarantine "$STAGE" 2>/dev/null || true
    codesign --verify --deep --strict "$STAGE" >/dev/null 2>&1 \
        || { to_trash "$STAGE"; fail "$(msg "Copied app signature is invalid. Existing app kept intact." "복사한 앱의 서명이 올바르지 않습니다. 기존 앱은 그대로 두었습니다.");"; }
    if [[ -e "$APP_DST" ]]; then
        mv "$APP_DST" "$BACKUP" || { to_trash "$STAGE"; fail "$(msg "Could not back up existing app." "기존 앱을 백업하지 못했습니다.");"; }
    fi
    if ! mv "$STAGE" "$APP_DST"; then
        [[ -e "$BACKUP" ]] && mv "$BACKUP" "$APP_DST"
        to_trash "$STAGE"
        fail "$(msg "Could not move app into place; restored previous copy." "앱을 제자리로 옮기지 못해 기존 앱을 복원했습니다.")"
    fi
    to_trash "$BACKUP"
fi

# 2) Virtual Microphone Driver
DRIVER="$SCRIPT_DIR/NDBusMic.driver"
say "2/4 $(msg "Virtual microphone (NDBus Mic)" "가상 마이크 (NDBus Mic)")"
if [[ -d "$DRIVER" ]]; then
    install_driver=0
    case "$DRIVER_MODE" in
        yes) install_driver=1 ;;
        ask)
            if [[ "$DRY_RUN" == 1 ]]; then
                say "    [dry-run] $(msg "Would ask whether this is the Remote Mac before installing the driver." "원격 맥인지 확인한 뒤 드라이버를 설치합니다.")"
            elif [[ -t 0 ]]; then
                read -r -p "    $(msg "Is this the Remote Mac (to receive mic input)? Install the virtual mic driver? [y/N] " "이 맥이 원격 맥(마이크 입력을 받을 맥)인가요? 가상 마이크 드라이버를 설치할까요? [y/N] ")" answer
                [[ "$answer" == [yY]* ]] && install_driver=1
            fi ;;
    esac
    if [[ "$install_driver" == 1 ]]; then
        if [[ "$DRY_RUN" == 1 ]]; then
            say "    [dry-run] $(msg "Would run install-driver.sh install (not executed in dry-run)." "install-driver.sh install을 실행할 예정입니다(드라이런에서는 실행하지 않음).")"
        elif [[ -x "$SCRIPT_DIR/install-driver.sh" ]]; then
            export NDBUS_DRIVER_BUNDLE="$DRIVER"
            if "$SCRIPT_DIR/install-driver.sh" install; then
                say "    $(msg "Virtual microphone installed. Reboot if it does not appear in Sound settings." "가상 마이크를 설치했습니다. 소리 설정에 보이지 않으면 재시동해 주세요.")"
            else
                say "    $(msg "Driver install was blocked. You can install BlackHole 2ch as a fallback: brew install blackhole-2ch" "가상 마이크 설치가 막혔습니다. 대신 BlackHole 2ch를 설치할 수 있습니다: brew install blackhole-2ch")"
            fi
        else
            say "    $(msg "install-driver.sh not found. Install BlackHole 2ch as an alternative: https://existential.audio/blackhole/" "install-driver.sh가 없습니다. 대신 BlackHole 2ch를 설치해 주세요: https://existential.audio/blackhole/")"
        fi
    else
        say "    $(msg "Skipped (not needed on the Main Mac)." "건너뜁니다(메인 맥에는 필요하지 않습니다).")"
    fi
else
    say "    $(msg "NDBusMic.driver not found next to installer; skipped." "NDBusMic.driver가 없어 건너뜁니다. 원격 맥에는 드라이버 또는 BlackHole 2ch가 필요합니다.")"
fi

# 3) Launch at Login
say "3/4 $(msg "Launch at Login:" "로그인 시 자동 실행:") $PLIST"
register=0
case "$LOGIN_MODE" in
    yes) register=1 ;;
    auto) { [[ -e "$PLIST" || "$HAD_APP" == 0 ]] && register=1; } ;;
esac
if [[ "$register" == 0 ]]; then
    say "    $(msg "Skipped (keeping existing Launch at Login preference off)." "건너뜁니다(이미 꺼 둔 자동 실행 설정을 유지합니다).")"
elif [[ "$DRY_RUN" == 1 ]]; then
    echo "  [dry-run] Write LaunchAgent plist (RunAtLoad=true, KeepAlive=false)"
else
    mkdir -p "$AGENTS_DIR" || fail "$(msg "Could not create $AGENTS_DIR." "$AGENTS_DIR 폴더를 만들 수 없습니다.")"
    APP_XML="$(xml_escape "$APP_DST")"
    TMP_PLIST="$PLIST.tmp.$$"
    cat > "$TMP_PLIST" <<PLIST || fail "$(msg "Could not write LaunchAgent plist." "LaunchAgent 파일을 쓰지 못했습니다.")"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LABEL</string>
    <key>ProgramArguments</key>
    <array><string>/usr/bin/open</string><string>-a</string><string>$APP_XML</string></array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><false/>
    <key>LimitLoadToSessionType</key><string>Aqua</string>
    <key>ProcessType</key><string>Interactive</string>
</dict>
</plist>
PLIST
    if ! plutil -lint "$TMP_PLIST" >/dev/null 2>&1; then
        to_trash "$TMP_PLIST"
        fail "$(msg "Generated LaunchAgent plist failed validation." "LaunchAgent 파일 형식이 올바르지 않습니다.")"
    fi
    mv -f "$TMP_PLIST" "$PLIST" || fail "$(msg "Could not install LaunchAgent plist." "LaunchAgent 파일을 제자리에 놓지 못했습니다.")"
    if [[ "$OPEN_APP" == 0 ]]; then
        say "    --no-open: $(msg "Skipped launchctl bootstrap; applies on next login." "지금 실행되지 않도록 launchd에는 올리지 않았습니다. 다음 로그인부터 적용됩니다.")"
    elif [[ "$USE_LAUNCHCTL" == 1 && "$AGENTS_DIR" == "$DEFAULT_AGENTS_DIR" ]]; then
        launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
        launchctl bootstrap "gui/$(id -u)" "$PLIST" >/dev/null 2>&1 || say "    $(msg "Could not bootstrap launchd now; applies on next login." "launchd에 바로 올리지 못했습니다. 다음 로그인부터 적용됩니다.")"
    fi
    say "    $(msg "Registered (KeepAlive=false, so quitting from the menu bar stays quit)." "등록했습니다. 메뉴 막대에서 종료하면 다시 켜지지 않습니다.")"
fi

# 4) Launch & Permission Guidance
say "4/4 $(msg "Open app" "앱 실행")"
OPEN_CMD="${NDBUS_OPEN_CMD:-open}"
OPEN_FAILED=0
if [[ "$OPEN_APP" == 1 ]]; then
    run "$OPEN_CMD" "$APP_DST" || { OPEN_FAILED=1; echo "    $(msg "Could not open app." "앱을 열지 못했습니다.")" >&2; }
else
    say "    (--no-open)"
fi

if [[ "$IS_KO" == 1 ]]; then
    cat <<'GUIDE'

처음 한 번만 macOS 권한을 허용해 주세요:
  - 로컬 네트워크: 썬더볼트 브릿지로 다른 맥을 찾고 연결할 때 필요합니다.
  - 마이크 (메인 맥): 마이크 소리를 원격 맥의 가상 마이크로 보낼 때 필요합니다.
  - 시스템 오디오 녹음 (원격 맥): 원격 맥의 소리를 메인 맥으로 보낼 때 필요합니다.
상단 메뉴 막대의 ON/OFF 표시를 눌러 전체 공유를 켜고 끌 수 있습니다.
GUIDE
else
    cat <<'GUIDE'

Allow these macOS permissions once when prompted:
  - Local Network: Discover and stream audio with your other Mac over Thunderbolt Bridge.
  - Microphone (Main Mac): Stream your microphone to the Remote Mac's virtual mic.
  - System Audio Recording (Remote Mac): Capture Remote Mac audio to play on the Main Mac.
Click the waveform status icon in the menu bar to toggle sharing ON/OFF.
GUIDE
fi

if [[ "$OPEN_FAILED" == 1 ]]; then
    echo "$(msg "App was installed, but could not be opened automatically. Open NDBus from /Applications." "설치는 끝났지만 앱을 자동으로 열지 못했습니다. /Applications에서 NDBus를 직접 열어 주세요.")" >&2
    pause_end
    exit 1
fi
if [[ "$DRY_RUN" == 1 ]]; then
    say "$(msg "Dry-run completed. No changes were made." "드라이런을 마쳤습니다. 실제로 바뀐 것은 없습니다.")"
else
    say "$(msg "Installation complete." "설치를 마쳤습니다.")"
fi
pause_end
exit 0
