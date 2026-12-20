#!/bin/bash
# NDBus one-click uninstaller.
#   Scripts/Uninstall.command [--dry-run] [--driver yes|no|ask] [--purge-config]
#                             [--no-quit-running] [--no-launchctl]
#                             [--applications-dir <dir>] [--launch-agents-dir <dir>]
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DRY_RUN=0
DRIVER_MODE=ask
PURGE_CONFIG=0
QUIT_RUNNING=1
USE_LAUNCHCTL=1
APPS_DIR="/Applications"
AGENTS_DIR="$HOME/Library/LaunchAgents"
DEFAULT_AGENTS_DIR="$HOME/Library/LaunchAgents"
CONFIG_DIR="$HOME/Library/Application Support/NDBus"
LABEL="com.ndbus.app"

detect_korean() {
    if [[ -n "${NDBUS_LANG:-}" ]]; then [[ "$NDBUS_LANG" == ko* ]]; return; fi
    if [[ "${LC_ALL:-${LANG:-}}" == ko* ]]; then return 0; fi
    local first_lang
    first_lang="$(defaults read -g AppleLanguages 2>/dev/null | sed -n '2p' | tr -d ' ",' || true)"
    [[ "$first_lang" == ko* ]]
}

IS_KO=0
if detect_korean; then IS_KO=1; fi
msg() { if [[ "$IS_KO" == 1 ]]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }

need_value() {
    if [[ $# -lt 2 || -z "$2" ]]; then
        echo "Option $1 requires a value." >&2
        exit 2
    fi
}
absolute() { case "$1" in /*) printf '%s' "$1" ;; *) printf '%s/%s' "$PWD" "${1#./}" ;; esac; }

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        --driver) need_value "$@"; DRIVER_MODE="$2"; shift 2 ;;
        --purge-config) PURGE_CONFIG=1; shift ;;
        --no-quit-running) QUIT_RUNNING=0; shift ;;
        --no-launchctl) USE_LAUNCHCTL=0; shift ;;
        --applications-dir) need_value "$@"; APPS_DIR="$(absolute "$2")"; shift 2 ;;
        --launch-agents-dir) need_value "$@"; AGENTS_DIR="$(absolute "$2")"; shift 2 ;;
        --config-dir) need_value "$@"; CONFIG_DIR="$(absolute "$2")"; shift 2 ;;
        -h|--help) sed -n '2,5p' "$0"; exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done
[[ "$DRIVER_MODE" == yes || "$DRIVER_MODE" == no || "$DRIVER_MODE" == ask ]] || { echo "--driver must be yes, no, or ask." >&2; exit 2; }

to_trash() {
    [[ -e "$1" ]] || return 0
    if [[ "$DRY_RUN" == 1 ]]; then
        echo "  [dry-run] trash $1"
        return 0
    fi
    /usr/bin/trash "$1" >/dev/null 2>&1 || mv "$1" "$HOME/.Trash/$(basename "$1").$$.$RANDOM"
}

echo "$(msg "Starting NDBus removal." "NDBus 제거를 시작합니다.")"
[[ "$DRY_RUN" == 1 ]] && echo "$(msg "(dry-run: no files will be modified)" "(드라이런: 실제로 아무것도 바꾸지 않습니다)")"

if [[ "$DRY_RUN" == 0 && "$QUIT_RUNNING" == 1 ]] && pgrep -x NDBus >/dev/null 2>&1; then
    echo "1/4 $(msg "Quitting NDBus..." "NDBus 종료 중...")"
    osascript -e "tell application id \"$LABEL\" to quit" >/dev/null 2>&1 || true
    sleep 1
else
    echo "1/4 $(msg "Quit running app: skipped" "실행 중 앱 종료: 건너뜀")"
fi

PLIST="$AGENTS_DIR/$LABEL.plist"
echo "2/4 $(msg "Remove LaunchAgent:" "자동 실행(LaunchAgent) 제거:") $PLIST"
if [[ "$DRY_RUN" == 0 && "$USE_LAUNCHCTL" == 1 && "$AGENTS_DIR" == "$DEFAULT_AGENTS_DIR" ]]; then
    launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
fi
to_trash "$PLIST"

APP_DST="$APPS_DIR/NDBus.app"
echo "3/4 $(msg "Remove app:" "앱 제거:") $APP_DST"
to_trash "$APP_DST"

echo "4/4 $(msg "Virtual microphone driver & saved settings" "가상 마이크 드라이버 및 설정")"
remove_driver=0
if [[ -d "/Library/Audio/Plug-Ins/HAL/NDBusMic.driver" ]]; then
    case "$DRIVER_MODE" in
        yes) remove_driver=1 ;;
        ask)
            if [[ "$DRY_RUN" == 1 ]]; then
                echo "  [dry-run] $(msg "Would ask whether to uninstall NDBusMic.driver." "NDBusMic.driver 제거 여부를 묻습니다.")"
            elif [[ -t 0 ]]; then
                read -r -p "    $(msg "Remove NDBusMic.driver (requires admin password)? [y/N] " "가상 마이크 드라이버(NDBusMic.driver)도 제거할까요? (관리자 암호 필요) [y/N] ")" answer
                [[ "$answer" == [yY]* ]] && remove_driver=1
            fi ;;
    esac
fi
if [[ "$remove_driver" == 1 ]]; then
    if [[ "$DRY_RUN" == 1 ]]; then
        echo "  [dry-run] install-driver.sh uninstall"
    elif [[ -x "$SCRIPT_DIR/install-driver.sh" ]]; then
        "$SCRIPT_DIR/install-driver.sh" uninstall || true
    else
        sudo rm -rf "/Library/Audio/Plug-Ins/HAL/NDBusMic.driver"
        sudo killall coreaudiod 2>/dev/null || true
    fi
fi

if [[ "$PURGE_CONFIG" == 1 ]]; then
    to_trash "$CONFIG_DIR"
elif [[ "$DRY_RUN" == 0 && -t 0 && -d "$CONFIG_DIR" ]]; then
    read -r -p "    $(msg "Also delete saved settings ($CONFIG_DIR)? [y/N] " "저장된 설정($CONFIG_DIR)도 삭제할까요? [y/N] ")" answer
    [[ "$answer" == [yY]* ]] && to_trash "$CONFIG_DIR"
fi

echo "$(msg "Uninstall complete." "제거를 마쳤습니다.")"
if [[ "$DRY_RUN" == 0 && -t 0 ]]; then
    echo
    read -r -n 1 -p "$(msg "Press any key to close this window." "아무 키나 누르면 창을 닫습니다.")" _
    echo
fi
exit 0
