#!/bin/bash
# Installs, uninstalls, or checks the status of the NDBus Mic CoreAudio HAL driver.
#   Scripts/install-driver.sh {install|uninstall|status|--blackhole-hint}
set -euo pipefail

scripts_dir="${BASH_SOURCE[0]%/*}"
if [[ "$scripts_dir" == "${BASH_SOURCE[0]}" ]]; then scripts_dir=.; fi
hal_dir=/Library/Audio/Plug-Ins/HAL
driver_name=NDBusMic.driver
destination="$hal_dir/$driver_name"
bundle="${NDBUS_DRIVER_BUNDLE:-$scripts_dir/../Drivers/NDBusMic/build/$driver_name}"
staging="$hal_dir/.ndbus-install"
previous="$staging/previous/$driver_name"

detect_korean() {
    if [[ -n "${NDBUS_LANG:-}" ]]; then [[ "$NDBUS_LANG" == ko* ]]; return; fi
    [[ "${LC_ALL:-${LANG:-}}" == ko* ]]
}

IS_KO=0
if detect_korean; then IS_KO=1; fi
msg() { if [[ "$IS_KO" == 1 ]]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }

blackhole_hint() {
    printf '%s\n' "$(msg \
        'To install BlackHole 2ch as a fallback, run: brew install blackhole-2ch (or download from https://existential.audio/blackhole/)' \
        'BlackHole 2ch를 대신 설치하려면 brew install blackhole-2ch를 실행하세요. (공식 사이트: https://existential.audio/blackhole/)')"
    printf '%s\n' "$(msg \
        'After installing, restart your Mac and select BlackHole 2ch as your microphone input.' \
        '설치 후 맥을 재시동하고 마이크 입력에서 BlackHole 2ch를 선택하세요.')"
}

read_devices() {
    audio_devices=""
    IFS= read -r -d '' audio_devices < <(/usr/sbin/system_profiler SPAudioDataType && printf '\0')
}

has_device() {
    /usr/bin/grep -Eq "^[[:space:]]+($1):[[:space:]]*$" <<< "$audio_devices"
}

report_device() {
    local name="$1" path="$2" pattern="$3" installed=no recognized=no
    if [[ -d "$path" ]]; then installed=yes; fi
    if has_device "$pattern"; then recognized=yes; fi
    printf '%s | bundle=%s | CoreAudio=%s\n' "$name" "$installed" "$recognized"
}

as_root() {
    if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
        "$@"
    else
        /usr/bin/sudo "$@"
    fi
}

restart_audio() {
    if /usr/bin/pgrep -x coreaudiod >/dev/null; then
        as_root /usr/bin/killall coreaudiod
    fi
}

cleanup_change() {
    if [[ -e "$previous" || -L "$previous" ]]; then
        if [[ ! -e "$destination" && ! -L "$destination" ]]; then
            if ! as_root /bin/mv -n "$previous" "$hal_dir/" || [[ -e "$previous" || -L "$previous" ]]; then
                printf '%s %s\n' "$(msg 'Failed to restore previous driver. Backup left at:' '이전 드라이버를 복구하지 못했습니다. 백업 위치:')" "$previous" >&2
                return 1
            fi
        fi
    fi
    as_root /bin/rm -rf -- "$staging"
}

begin_change() {
    if ! as_root /bin/mkdir -m 755 "$staging"; then
        printf '%s %s\n' "$(msg 'Could not create staging directory. Check if another install is running:' '설치 작업 폴더를 만들지 못했습니다. 다른 설치·제거가 진행 중인지 확인해 주세요:')" "$staging" >&2
        return 1
    fi
    trap cleanup_change EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
}

install_driver() (
    if [[ ! -d "$bundle" || -L "$bundle" ]]; then
        printf '%s %s\n' "$(msg 'Driver bundle not found:' '설치할 드라이버 번들이 없습니다:')" "$bundle" >&2
        blackhole_hint
        return 1
    fi
    if ! /usr/bin/codesign -vvv --strict "$bundle"; then
        printf '%s\n' "$(msg 'Driver code signature verification failed.' '드라이버 서명을 확인할 수 없습니다.')" >&2
        blackhole_hint
        return 1
    fi

    as_root /bin/mkdir -p "$hal_dir"
    begin_change
    local candidate="$staging/$driver_name"
    as_root /bin/cp -RP "$bundle" "$candidate"
    as_root /usr/sbin/chown -hRP root:wheel "$candidate"
    as_root /bin/chmod -RP go-w "$candidate"
    if [[ -L "$candidate" ]] || ! /usr/bin/codesign -vvv --strict "$candidate"; then
        printf '%s\n' "$(msg 'Staged driver signature verification failed.' '설치용 복사본의 서명을 확인할 수 없습니다.')" >&2
        blackhole_hint
        return 1
    fi
    if [[ -e "$destination" || -L "$destination" ]]; then
        as_root /bin/mkdir "$staging/previous"
        as_root /bin/mv "$destination" "$staging/previous/"
    fi
    as_root /bin/mv -n "$candidate" "$hal_dir/"
    if [[ -e "$candidate" || -L "$candidate" ]]; then
        printf '%s\n' "$(msg 'Could not move driver into place. Run status to check current state.' '드라이버를 교체하지 못했습니다. 현재 상태를 확인하려면 status를 실행하세요.')" >&2
        return 1
    fi

    restart_audio
    for attempt in 1 2 3 4 5; do
        if read_devices && has_device 'NDBus Mic'; then
            printf '%s\n' "$(msg 'NDBus Mic is recognized by CoreAudio.' 'CoreAudio에서 NDBus Mic을 찾았습니다.')"
            return 0
        fi
        if [[ "$attempt" != 5 ]]; then /bin/sleep 1; fi
    done
    printf '%s\n' "$(msg 'CoreAudio did not recognize NDBus Mic.' 'CoreAudio에서 NDBus Mic을 찾지 못했습니다.')" >&2
    printf '%s %q uninstall\n' "$(msg 'To remove the driver, run:' '드라이버를 제거하려면 실행하세요:')" "$0" >&2
    blackhole_hint
    return 1
)

uninstall_driver() (
    if [[ -d "$hal_dir" ]]; then
        begin_change
        if [[ -e "$destination" || -L "$destination" ]]; then
            as_root /bin/rm -rf -- "$destination"
            restart_audio
            printf '%s\n' "$(msg 'Removed NDBus Mic.' 'NDBus Mic을 제거했습니다.')"
            return 0
        fi
    fi
    printf '%s\n' "$(msg 'NDBus Mic is not installed.' '제거할 NDBus Mic이 없습니다.')"
)

if (( $# != 1 )); then
    printf 'Usage: %s {install|uninstall|status|--blackhole-hint}\n' "$0" >&2
    exit 2
fi

case "$1" in
    install) install_driver ;;
    uninstall) uninstall_driver ;;
    status)
        if ! read_devices; then
            printf '%s\n' "$(msg 'Could not query CoreAudio devices.' 'CoreAudio 장치를 조회하지 못했습니다.')" >&2
            exit 1
        fi
        report_device 'NDBus Mic' "$destination" 'NDBus Mic'
        report_device 'BlackHole 2ch' "$hal_dir/BlackHole2ch.driver" 'BlackHole 2ch|BlackHole'
        ;;
    --blackhole-hint) blackhole_hint ;;
    *)
        printf 'Usage: %s {install|uninstall|status|--blackhole-hint}\n' "$0" >&2
        exit 2
        ;;
esac
