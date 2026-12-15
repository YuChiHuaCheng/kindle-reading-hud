#!/bin/sh
# Kindle Reading HUD v1.3.0 - Shared library (POSIX sh for Kindle busybox)

PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"
export PATH

HUD_VERSION="1.3.0"

EXT_DIR="${HUD_EXT_DIR:-/mnt/us/extensions/reading-hud}"
DATA_DIR="${HUD_DATA_DIR:-/mnt/us/reading-hud}"
CONF_FILE="$DATA_DIR/config.conf"
LOCAL_DAILY_TSV="$DATA_DIR/daily.tsv"
HUD_LOG="$DATA_DIR/hud.log"
DIAG_FILE="$DATA_DIR/diag.txt"

# High-frequency runtime files live in RAM (/tmp) to protect eMMC flash & speed up redraws
RUN_DIR="${HUD_RUN_DIR:-/tmp/reading-hud}"
PID_FILE="$RUN_DIR/daemon.pid"
TOUCH_PID_FILE="$RUN_DIR/touch.pid"
RUNTIME_ENV="$RUN_DIR/runtime.env"
LAST_TOUCH_FILE="$RUN_DIR/last_touch.ts"
RUN_HIDDEN_FILE="$RUN_DIR/hud_hidden"

# Built-in defaults (overridden by /mnt/us/reading-hud/config.conf)
# Language: "auto" (follow Kindle system locale) / "zh" / "en"
HUD_LANG="auto"

# Tap bottom-center HUD text to toggle hide/show while reading (1=enabled, 0=disabled)
TAP_FOOTER_HIDE=1

# Optional explicit overrides (leave empty for automatic multi-path / multi-device detection)
FBINK_PATH=""
TOUCH_DEV_OVERRIDE=""

# Fonts: leave FONT_PATH empty to auto-select per system language
LEGACY_DEFAULT_FONT_ZH="/usr/java/lib/fonts/STHeitiBold.ttf"
FONT_PATH=""
FONT_PATH_ZH="/usr/java/lib/fonts/STHeitiBold.ttf"
FONT_PATH_EN="/usr/java/lib/fonts/Amazon-Ember-Bold.ttf"

# Font size (px): leave empty to auto-scale by screen DPI tier (167/212/300 DPI) & language
FONT_PX=""
FONT_PX_ZH=""
FONT_PX_EN=""

# Labels (customizable per language)
LABEL_TODAY_ZH="今日"
LABEL_SESSION_ZH="本次"
LABEL_TODAY_EN="Today"
LABEL_SESSION_EN="Session"

# Footer geometry (leave BOT_H / BOT_BOTTOM_MARGIN empty to auto-scale by screen DPI tier)
BOT_H=""
BOT_BOTTOM_MARGIN=""
BOT_BOTTOM_MARGIN_ZH=""
BOT_BOTTOM_MARGIN_EN=""
SIDE_MARGIN=120
HUD_PADDING="VERTICAL"
WAVEFORM="GL16"
PAGE_TURN_DELAY_US=260000
UPSTREAM_TSV="/mnt/us/reading-time/reading-time.tsv"
IDLE_PAUSE_SEC=300
SESSION_RESET_SEC=600
ENABLE_TOAST=1

# Daemon polling tuning (seconds)
READ_POLL_SEC=2
UPSTREAM_POLL_SEC=5

# Runtime resolved state
FBINK="/mnt/us/libkh/bin/fbink"
ACTIVE_LANG="zh"
LANG_SOURCE="default"
HUD_HIDDEN=0
ACTIVE_FONT_PX=23
ACTIVE_BOT_H=36
ACTIVE_BOT_BOTTOM_MARGIN=10
HUD_FONT=""
CJK_FONT=""
SCREEN_W=1072
SCREEN_H=1448
BOT_Y=1402
EFFECTIVE_SIDE_MARGIN=120
SCREEN_ORIENT="U"
TOUCH_UNPACKER=""

# Cached formatting & width state (avoids redundant per-tick forks)
LAST_BUILD_CACHE_KEY=""
HUD_TEXT=""
HUD_TEXT_FALLBACK=""
HUD_EST_W=0
FMT_HM_OUT=""
DETECTED_WIN_W=0
DETECTED_WIN_H=0

ensure_dirs() {
    mkdir -p "$RUN_DIR" 2>/dev/null || true
    if [ -n "$HUD_DATA_DIR" ] || [ -d "/mnt/us" ]; then
        mkdir -p "$DATA_DIR" 2>/dev/null || true
    fi
}

load_config() {
    if [ -r "$CONF_FILE" ]; then
        . "$CONF_FILE"
    fi
}

log_msg() {
    [ -d "$DATA_DIR" ] || return 0
    { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >> "$HUD_LOG"; } 2>/dev/null || true
}

rotate_log_if_needed() {
    [ -f "$HUD_LOG" ] || return 0
    LINES="$(wc -l < "$HUD_LOG" 2>/dev/null || echo 0)"
    if [ "$LINES" -gt 400 ] 2>/dev/null; then
        tail -n 150 "$HUD_LOG" > "$HUD_LOG.tmp" 2>/dev/null && mv "$HUD_LOG.tmp" "$HUD_LOG" 2>/dev/null || rm -f "$HUD_LOG.tmp" 2>/dev/null || true
    fi
}

get_prop() {
    lipc-get-prop "$1" "$2" 2>/dev/null
}

get_firmware_summary() {
    if [ -r /etc/prettyversion.txt ]; then
        head -n 1 /etc/prettyversion.txt 2>/dev/null | tr '\r\n' ' ' | sed 's/[[:space:]]\+/ /g; s/^ //; s/ $//'
    else
        echo "unknown"
    fi
}

# Read / write tap-to-hide runtime state in RAM (0=visible, 1=hidden; timing always stays ON)
read_hud_hidden() {
    HUD_HIDDEN=0
    if [ -r "$RUN_HIDDEN_FILE" ]; then
        HOT_H=""
        IFS= read -r HOT_H < "$RUN_HIDDEN_FILE" 2>/dev/null || true
        [ "$HOT_H" = "1" ] && HUD_HIDDEN=1
    fi
    return 0
}

set_hud_hidden() {
    NEW_H="${1:-0}"
    [ "$NEW_H" = "1" ] || NEW_H=0
    HUD_HIDDEN="$NEW_H"
    mkdir -p "$RUN_DIR" 2>/dev/null || true
    printf '%s\n' "$NEW_H" > "${RUN_HIDDEN_FILE}.tmp" 2>/dev/null && \
        mv "${RUN_HIDDEN_FILE}.tmp" "$RUN_HIDDEN_FILE" 2>/dev/null || rm -f "${RUN_HIDDEN_FILE}.tmp" 2>/dev/null || true
}

# Multi-path auto-discovery of FBInk across WinterBreak / AdBreak / Vera / KUAL / MRPI / KOReader
resolve_fbink() {
    if [ -n "$FBINK_PATH" ] && [ -x "$FBINK_PATH" ]; then
        FBINK="$FBINK_PATH"
        return 0
    fi
    PATH_FBINK="$(command -v fbink 2>/dev/null || true)"
    if [ -n "$PATH_FBINK" ] && [ -x "$PATH_FBINK" ]; then
        FBINK="$PATH_FBINK"
        return 0
    fi
    for candidate in \
        /mnt/us/libkh/bin/fbink \
        /mnt/us/linkss/bin/fbink \
        /mnt/us/extensions/MRInstaller/bin/KHF/fbink \
        /mnt/us/extensions/MRInstaller/bin/PW2/fbink \
        /mnt/us/extensions/MRInstaller/bin/K3/fbink \
        /mnt/us/koreader/fbink \
        /mnt/us/bin/fbink
    do
        if [ -x "$candidate" ]; then
            FBINK="$candidate"
            return 0
        fi
    done
    FBINK="/mnt/us/libkh/bin/fbink"
    return 1
}

read_locale_file() {
    FPATH="$1"
    [ -r "$FPATH" ] || return 1
    awk -F '=' '
        /^[[:space:]]*(LC_ALL|LANG|locale)[[:space:]]*=/ {
            key = $1
            val = $2
            sub(/#.*/, "", val)
            gsub(/^[[:space:]"'"'"']+|[[:space:]"'"'"']+$/, "", val)
            if (val != "") {
                if (key ~ /LC_ALL/) lc = val
                else if (key ~ /LANG/) lg = val
                else loc = val
            }
        }
        END {
            if (lc != "") print lc
            else if (lg != "") print lg
            else if (loc != "") print loc
        }
    ' "$FPATH" 2>/dev/null
}

# Detect active language ("zh" or "en") from HUD_LANG override or Kindle system locale
detect_active_lang() {
    REQ_LANG="$(printf '%s' "${HUD_LANG:-auto}" | tr 'A-Z' 'a-z')"
    case "$REQ_LANG" in
        zh|zh_*|zh-*|cn|chinese)
            ACTIVE_LANG="zh"
            LANG_SOURCE="config:$HUD_LANG"
            return 0
            ;;
        en|en_*|en-*|english)
            ACTIVE_LANG="en"
            LANG_SOURCE="config:$HUD_LANG"
            return 0
            ;;
    esac

    RAW_LOCALE=""
    LANG_SOURCE="fallback"

    if [ -r /var/local/system/locale ]; then
        RAW_LOCALE="$(read_locale_file /var/local/system/locale)"
        [ -n "$RAW_LOCALE" ] && LANG_SOURCE="sysfile:$RAW_LOCALE"
    fi
    if [ -z "$RAW_LOCALE" ] && command -v lipc-get-prop >/dev/null 2>&1; then
        RAW_LOCALE="$(get_prop com.lab126.locale locale)"
        [ -n "$RAW_LOCALE" ] && LANG_SOURCE="lipc:$RAW_LOCALE"
    fi
    if [ -z "$RAW_LOCALE" ] && [ -r /var/local/java/prefs/com.amazon.ebook.framework/prefs ]; then
        RAW_LOCALE="$(read_locale_file /var/local/java/prefs/com.amazon.ebook.framework/prefs)"
        [ -n "$RAW_LOCALE" ] && LANG_SOURCE="javaprefs:$RAW_LOCALE"
    fi
    if [ -z "$RAW_LOCALE" ]; then
        RAW_LOCALE="${LC_ALL:-$LANG}"
        [ -n "$RAW_LOCALE" ] && LANG_SOURCE="env:$RAW_LOCALE"
    fi

    LOC_LOWER="$(printf '%s' "$RAW_LOCALE" | tr 'A-Z' 'a-z')"
    case "$LOC_LOWER" in
        *zh*)
            ACTIVE_LANG="zh"
            ;;
        *[a-z]*)
            ACTIVE_LANG="en"
            ;;
        *)
            ACTIVE_LANG="zh"
            ;;
    esac
}

detect_screen_dimensions() {
    NEW_W="$SCREEN_W"
    NEW_H="$SCREEN_H"
    if command -v xwininfo >/dev/null 2>&1; then
        XROOT="$(DISPLAY=:0 xwininfo -root 2>/dev/null)"
        if [ -n "$XROOT" ]; then
            XW=""
            XH=""
            set -- $(printf '%s\n' "$XROOT" | awk '
                /Width:/  { w = $2 }
                /Height:/ { h = $2 }
                END { if (w != "" && h != "") print w, h }
            ')
            XW="$1"
            XH="$2"
            case "$XW" in ''|*[!0-9]*) XW="" ;; esac
            case "$XH" in ''|*[!0-9]*) XH="" ;; esac
            [ -n "$XW" ] && [ "$XW" -gt 100 ] && NEW_W="$XW"
            [ -n "$XH" ] && [ "$XH" -gt 100 ] && NEW_H="$XH"
        fi
    fi
    SCREEN_W="$NEW_W"
    SCREEN_H="$NEW_H"
}

# Resolve DPI-tier & language-aware font size, footer height, vertical margin & wrap clamp
resolve_hud_settings() {
    MIN_DIM="$SCREEN_W"
    [ "$SCREEN_H" -lt "$MIN_DIM" ] && MIN_DIM="$SCREEN_H"

    if [ "$MIN_DIM" -lt 700 ]; then
        # 167 DPI tier (e.g. Basic KT3/KT4 600x800)
        AUTO_PX_ZH=15
        AUTO_PX_EN=17
        AUTO_BOT_H=24
        AUTO_BM_ZH=6
        AUTO_BM_EN=3
    elif [ "$MIN_DIM" -lt 900 ]; then
        # 212 DPI tier (e.g. KPW2 758x1024)
        AUTO_PX_ZH=18
        AUTO_PX_EN=21
        AUTO_BOT_H=28
        AUTO_BM_ZH=8
        AUTO_BM_EN=4
    else
        # 300 DPI tier (KPW3/4/5/6, Oasis 2/3, Scribe 1/2/3, KT5/6, Colorsoft)
        # Calibrated on KPW4 300 PPI: ZH 23px @ bm=8 (y=1404), EN 27px @ bm=6 (y=1406).
        AUTO_PX_ZH=23
        AUTO_PX_EN=27
        AUTO_BOT_H=36
        AUTO_BM_ZH=8
        AUTO_BM_EN=6
    fi

    # Font size resolution (backward-compatible with legacy config.conf FONT_PX=23)
    if [ "$ACTIVE_LANG" = "en" ]; then
        if [ -n "$FONT_PX_EN" ]; then
            ACTIVE_FONT_PX="$FONT_PX_EN"
        elif [ -n "$FONT_PX" ] && [ "$FONT_PX" != "23" ]; then
            ACTIVE_FONT_PX="$FONT_PX"
        else
            ACTIVE_FONT_PX="$AUTO_PX_EN"
        fi
    else
        if [ -n "$FONT_PX_ZH" ]; then
            ACTIVE_FONT_PX="$FONT_PX_ZH"
        elif [ -n "$FONT_PX" ] && [ "$FONT_PX" != "23" ]; then
            ACTIVE_FONT_PX="$FONT_PX"
        else
            ACTIVE_FONT_PX="$AUTO_PX_ZH"
        fi
    fi

    # Footer height & language-calibrated bottom margin resolution
    # Note: legacy config.conf had BOT_BOTTOM_MARGIN=10 tuned for ZH STHeitiBold;
    # under EN (Amazon-Ember-Bold), treat legacy 10 as auto so baseline aligns flush with native footer.
    if [ -n "$BOT_H" ] && { [ "$MIN_DIM" -ge 900 ] || [ "$BOT_H" != "36" ]; }; then
        ACTIVE_BOT_H="$BOT_H"
    else
        ACTIVE_BOT_H="$AUTO_BOT_H"
    fi

    if [ "$ACTIVE_LANG" = "en" ]; then
        if [ -n "$BOT_BOTTOM_MARGIN_EN" ]; then
            ACTIVE_BOT_BOTTOM_MARGIN="$BOT_BOTTOM_MARGIN_EN"
        elif [ -n "$BOT_BOTTOM_MARGIN" ] && [ "$BOT_BOTTOM_MARGIN" != "10" ]; then
            ACTIVE_BOT_BOTTOM_MARGIN="$BOT_BOTTOM_MARGIN"
        else
            ACTIVE_BOT_BOTTOM_MARGIN="$AUTO_BM_EN"
        fi
        AUTO_BM="$AUTO_BM_EN"
    else
        if [ -n "$BOT_BOTTOM_MARGIN_ZH" ]; then
            ACTIVE_BOT_BOTTOM_MARGIN="$BOT_BOTTOM_MARGIN_ZH"
        elif [ -n "$BOT_BOTTOM_MARGIN" ] && [ "$BOT_BOTTOM_MARGIN" != "10" ]; then
            ACTIVE_BOT_BOTTOM_MARGIN="$BOT_BOTTOM_MARGIN"
        else
            ACTIVE_BOT_BOTTOM_MARGIN="$AUTO_BM_ZH"
        fi
        AUTO_BM="$AUTO_BM_ZH"
    fi

    case "$ACTIVE_FONT_PX" in ''|*[!0-9]*) ACTIVE_FONT_PX="$AUTO_PX_ZH" ;; esac
    case "$ACTIVE_BOT_H" in ''|*[!0-9]*) ACTIVE_BOT_H="$AUTO_BOT_H" ;; esac
    case "$ACTIVE_BOT_BOTTOM_MARGIN" in ''|*[!0-9]*) ACTIVE_BOT_BOTTOM_MARGIN="$AUTO_BM" ;; esac

    BOT_Y=$((SCREEN_H - ACTIVE_BOT_H - ACTIVE_BOT_BOTTOM_MARGIN))
    [ "$BOT_Y" -lt 0 ] && BOT_Y=0

    # Clamp SIDE_MARGIN so narrow screens keep single-line horizontal width
    EFFECTIVE_SIDE_MARGIN="$SIDE_MARGIN"
    case "$EFFECTIVE_SIDE_MARGIN" in ''|*[!0-9]*) EFFECTIVE_SIDE_MARGIN=120 ;; esac
    MIN_USABLE=360
    [ "$SCREEN_W" -lt 700 ] && MIN_USABLE=280
    MAX_SAFE_MARGIN=$(((SCREEN_W - MIN_USABLE) / 2))
    [ "$MAX_SAFE_MARGIN" -lt 20 ] && MAX_SAFE_MARGIN=20
    if [ "$EFFECTIVE_SIDE_MARGIN" -gt "$MAX_SAFE_MARGIN" ]; then
        EFFECTIVE_SIDE_MARGIN="$MAX_SAFE_MARGIN"
    fi
    return 0
}

# Recompute layout if screen orientation / dimensions changed (e.g. portrait <-> landscape)
# Returns 0 if geometry changed, 1 if unchanged.
sync_screen_geometry_if_changed() {
    CAND_W="${1:-0}"
    CAND_H="${2:-0}"

    case "$CAND_W" in ''|*[!0-9]*) CAND_W=0 ;; esac
    case "$CAND_H" in ''|*[!0-9]*) CAND_H=0 ;; esac

    OLD_W="$SCREEN_W"
    OLD_H="$SCREEN_H"

    if [ "$CAND_W" -gt 100 ] && [ "$CAND_H" -gt 100 ]; then
        if [ "$CAND_W" -eq "$OLD_W" ] && [ "$CAND_H" -eq "$OLD_H" ]; then
            return 1
        fi
        # Verify via xwininfo -root so a non-fullscreen dialog cannot corrupt screen dimensions
        detect_screen_dimensions
    else
        detect_screen_dimensions
    fi

    if [ "$SCREEN_W" -ne "$OLD_W" ] || [ "$SCREEN_H" -ne "$OLD_H" ]; then
        if command -v lipc-get-prop >/dev/null 2>&1; then
            ORI="$(get_prop com.lab126.winmgr orientation)"
            [ -n "$ORI" ] && SCREEN_ORIENT="$ORI"
        fi
        resolve_hud_settings
        LAST_BUILD_CACHE_KEY=""
        return 0
    fi
    return 1
}

resolve_hud_font() {
    HUD_FONT=""

    # Respect explicit user custom FONT_PATH (treat legacy default STHeitiBold as auto-by-language)
    if [ -n "$FONT_PATH" ] && [ "$FONT_PATH" != "$LEGACY_DEFAULT_FONT_ZH" ] && [ -f "$FONT_PATH" ]; then
        HUD_FONT="$FONT_PATH"
        CJK_FONT="$HUD_FONT"
        return 0
    fi

    if [ "$ACTIVE_LANG" = "en" ]; then
        if [ -n "$FONT_PATH_EN" ] && [ -f "$FONT_PATH_EN" ]; then
            HUD_FONT="$FONT_PATH_EN"
            CJK_FONT="$HUD_FONT"
            return 0
        fi
        for candidate in \
            /usr/java/lib/fonts/Amazon-Ember-Bold.ttf \
            /usr/java/lib/fonts/Amazon-Ember-Medium.ttf \
            /usr/java/lib/fonts/Amazon-Ember-Regular.ttf \
            /usr/java/lib/fonts/Bookerly-Bold.ttf \
            /usr/java/lib/fonts/Caecilia_LT_75_Bold.ttf \
            /usr/java/lib/fonts/Caecilia_LT_65_Medium.ttf \
            /usr/java/lib/fonts/FuturaMedium.ttf \
            /usr/java/lib/fonts/STHeitiBold.ttf
        do
            if [ -f "$candidate" ]; then
                HUD_FONT="$candidate"
                CJK_FONT="$HUD_FONT"
                return 0
            fi
        done
    else
        if [ -n "$FONT_PATH_ZH" ] && [ -f "$FONT_PATH_ZH" ]; then
            HUD_FONT="$FONT_PATH_ZH"
            CJK_FONT="$HUD_FONT"
            return 0
        fi
        for candidate in \
            /usr/java/lib/fonts/STHeitiBold.ttf \
            /usr/java/lib/fonts/STHeitiMedium.ttf \
            /usr/java/lib/fonts/STSongBold.ttf \
            /usr/java/lib/fonts/STSongMedium.ttf \
            /usr/java/lib/fonts/code2000.ttf
        do
            if [ -f "$candidate" ]; then
                HUD_FONT="$candidate"
                CJK_FONT="$HUD_FONT"
                return 0
            fi
        done
    fi

    CJK_FONT=""
    return 1
}

init_hud_env() {
    resolve_fbink || true
    detect_active_lang
    detect_screen_dimensions
    if command -v lipc-get-prop >/dev/null 2>&1; then
        ORI="$(get_prop com.lab126.winmgr orientation)"
        [ -n "$ORI" ] && SCREEN_ORIENT="$ORI"
    fi
    resolve_hud_settings
    resolve_hud_font || true
}

# Universal touch device discovery across MTK (PW5/6, KT5/6, Colorsoft, Scribe) and i.MX (PW2-4, Oasis, KT2-4)
# IMPORTANT: Check /proc/bus/input/devices BEFORE generic by-path/*i2c*-event so PMIC power buttons
# (e.g. platform-21a0000.i2c-platform-bd71827-power-event on KPW4) are never mistaken for the touchscreen!
find_touch_device() {
    TOUCH_DEV=""
    INPUT_DEVICES_FILE="${HUD_INPUT_DEVICES:-/proc/bus/input/devices}"
    BY_PATH_DIR="${HUD_BY_PATH_DIR:-/dev/input/by-path}"

    if [ -n "$TOUCH_DEV_OVERRIDE" ] && [ -r "$TOUCH_DEV_OVERRIDE" ]; then
        TOUCH_DEV="$TOUCH_DEV_OVERRIDE"
        return 0
    fi

    # 1. Canonical symlink on all modern MTK Bellatrix Kindles (PW5/6, KT5/6, Colorsoft, Scribe 1-3)
    if [ -z "$HUD_INPUT_DEVICES" ] && [ -r /dev/input/touch ]; then
        TOUCH_DEV="/dev/input/touch"
        return 0
    fi

    # 2. Scan /proc/bus/input/devices by known touch driver keywords (excluding power/button/sensor nodes),
    #    then fallback to ABS_MT capability bitmask
    if [ -r "$INPUT_DEVICES_FILE" ]; then
        CAND="$(awk '
            BEGIN { RS=""; IGNORECASE=1 }
            /touch|goodix|cyttsp|zforce|fts|synaptics|elan|mxt|pt_mt|ilitek|novatek|mtk-tpd|tpd|focaltech|himax|gt9|wacom|parade|hx8|stmicro/ && !/power|pmic|button|hall|accel|gyro|prox|als|light/ {
                if (match($0, /event[0-9]+/)) {
                    print "/dev/input/" substr($0, RSTART, RLENGTH)
                    exit
                }
            }
        ' "$INPUT_DEVICES_FILE" 2>/dev/null)"
        if [ -n "$CAND" ] && { [ -n "$HUD_INPUT_DEVICES" ] || [ -r "$CAND" ]; }; then
            TOUCH_DEV="$CAND"
            return 0
        fi

        CAND="$(awk '
            BEGIN { RS=""; IGNORECASE=1 }
            /B: ABS=[0-9a-fA-F ]{10,}/ && !/power|pmic|button|key|hall|accel|gyro|prox|light|als/ {
                if (match($0, /event[0-9]+/)) {
                    print "/dev/input/" substr($0, RSTART, RLENGTH)
                    exit
                }
            }
        ' "$INPUT_DEVICES_FILE" 2>/dev/null)"
        if [ -n "$CAND" ] && { [ -n "$HUD_INPUT_DEVICES" ] || [ -r "$CAND" ]; }; then
            TOUCH_DEV="$CAND"
            return 0
        fi
    fi

    # 3. Last-resort i2c by-path symlink (strictly excluding power/PMIC/button/sensor nodes)
    for p in "$BY_PATH_DIR"/*i2c*-event; do
        [ -r "$p" ] || continue
        case "$p" in
            *power*|*POWER*|*pmic*|*PMIC*|*button*|*key*|*hall*|*accel*|*gyro*|*prox*|*als*|*light*)
                continue
                ;;
        esac
        TOUCH_DEV="$p"
        return 0
    done

    [ -n "$TOUCH_DEV" ] && [ -r "$TOUCH_DEV" ]
}

# Detect available binary unpacker for 16-byte Linux input_event decoding (Kindle busybox + macOS)
detect_touch_unpacker() {
    TOUCH_UNPACKER=""
    if command -v hexdump >/dev/null 2>&1; then
        TEST_HD="$(printf '1234567890123456' | hexdump -v -e '8/2 "%u " "\n"' 2>/dev/null || true)"
        case "$TEST_HD" in
            *[0-9]*\ *[0-9]*\ *[0-9]*\ *[0-9]*\ *[0-9]*\ *[0-9]*\ *[0-9]*\ *[0-9]*)
                TOUCH_UNPACKER="hexdump"
                return 0
                ;;
        esac
    fi
    if command -v od >/dev/null 2>&1; then
        TEST_OD="$(printf '1234567890123456' | od -An -tu2 -v 2>/dev/null || true)"
        case "$TEST_OD" in
            *[0-9]*\ *[0-9]*)
                TOUCH_UNPACKER="od_u2"
                return 0
                ;;
        esac
    fi
    return 1
}

# Parse raw 16-byte ARM32 Linux input_event stream on stdin into:
#   "DOWN_X DOWN_Y UP_X UP_Y HAS_DOWN HAS_UP"
# Supports both multi-touch (ABS_MT_POSITION_X=53, ABS_MT_POSITION_Y=54, ABS_MT_TRACKING_ID=57)
# and single-touch (ABS_X=0, ABS_Y=1, BTN_TOUCH=330).
parse_touch_events_u16() {
    awk '
        BEGIN {
            idx = 0
            dx = -1; dy = -1; ux = -1; uy = -1
            has_down = 0; has_up = 0
        }
        {
            for (i = 1; i <= NF; i++) {
                idx++
                f[idx] = $i + 0
                if (idx == 8) {
                    ev_type = f[5]
                    ev_code = f[6]
                    ev_val  = f[7] + f[8] * 65536
                    if (ev_type == 3) {
                        if (ev_code == 53 || ev_code == 0) {
                            if (dx < 0) dx = ev_val
                            ux = ev_val
                            has_down = 1
                        } else if (ev_code == 54 || ev_code == 1) {
                            if (dy < 0) dy = ev_val
                            uy = ev_val
                            has_down = 1
                        } else if (ev_code == 57) {
                            if (f[7] == 65535 && f[8] == 65535) {
                                has_up = 1
                            } else {
                                has_down = 1
                            }
                        }
                    } else if (ev_type == 1 && ev_code == 330) {
                        if (ev_val == 0) has_up = 1
                        else has_down = 1
                    }
                    idx = 0
                }
            }
        }
        END {
            printf "%d %d %d %d %d %d\n", dx, dy, ux, uy, has_down, has_up
        }
    '
}

unpack_touch_chunk() {
    case "$TOUCH_UNPACKER" in
        hexdump)
            hexdump -v -e '8/2 "%u " "\n"' 2>/dev/null | parse_touch_events_u16
            ;;
        od_u2)
            od -An -tu2 -v 2>/dev/null | parse_touch_events_u16
            ;;
        *)
            printf -- '-1 -1 -1 -1 0 0\n'
            ;;
    esac
}

# Check whether tap coordinates (X, Y) fall inside the bottom-center HUD footer hit zone.
# Handles both portrait (SCREEN_W <= SCREEN_H) and landscape (SCREEN_W > SCREEN_H):
# On Kindle hardware, evdev touch axes stay in physical portrait space (PHYS_W=SCREEN_H, PHYS_H=SCREEN_W)
# even in landscape mode (verified on KPW4: landscape bottom-center reports x~=1048, y~=724).
is_footer_tap_hit() {
    TX="$1"
    TY="$2"
    SW="${3:-$SCREEN_W}"
    SH="${4:-$SCREEN_H}"
    ORI="${5:-${SCREEN_ORIENT:-L}}"

    [ "$TX" -ge 0 ] && [ "$TY" -ge 0 ] || return 1
    [ "$SW" -gt 100 ] && [ "$SH" -gt 100 ] || return 1

    if [ "$SW" -le "$SH" ]; then
        # Portrait mode (center 24%..76%, bottom 120px)
        MAX_X=$((SW + SW / 7))
        MAX_Y=$((SH + SH / 7))
        if [ "$TX" -le "$MAX_X" ] && [ "$TY" -le "$MAX_Y" ]; then
            MIN_X=$((SW * 24 / 100))
            MAX_HIT_X=$((SW * 76 / 100))
            MIN_Y=$((SH - 120))
            [ "$MIN_Y" -lt 0 ] && MIN_Y=0
            if [ "$TX" -ge "$MIN_X" ] && [ "$TX" -le "$MAX_HIT_X" ] && [ "$TY" -ge "$MIN_Y" ]; then
                return 0
            fi
        fi
        return 1
    fi

    # Landscape mode (SW > SH)
    PHYS_W="$SH"
    PHYS_H="$SW"

    # Case A: Driver reports rotated landscape coordinates (TX exceeds physical portrait width)
    if [ "$TX" -gt $((PHYS_W + 80)) ] && [ "$TX" -le $((SW + SW / 7)) ] && [ "$TY" -le $((SH + SH / 7)) ]; then
        MIN_X=$((SW * 24 / 100))
        MAX_HIT_X=$((SW * 76 / 100))
        MIN_Y=$((SH - 130))
        [ "$MIN_Y" -lt 0 ] && MIN_Y=0
        if [ "$TX" -ge "$MIN_X" ] && [ "$TX" -le "$MAX_HIT_X" ] && [ "$TY" -ge "$MIN_Y" ]; then
            return 0
        fi
        return 1
    fi

    # Case B: Unrotated physical portrait touch panel (standard on Kindle i.MX/MTK)
    # Verified on KPW4: ori=R landscape bottom-center reports x~=1033..1059 (near PHYS_W), y~=714..741;
    # ori=L (opposite rotation) places bottom-center near x<=130.
    if [ "$TX" -le $((PHYS_W + PHYS_W / 7)) ] && [ "$TY" -le $((PHYS_H + PHYS_H / 7)) ]; then
        MIN_PY=$((PHYS_H * 24 / 100))
        MAX_PY=$((PHYS_H * 76 / 100))
        if [ "$TY" -ge "$MIN_PY" ] && [ "$TY" -le "$MAX_PY" ]; then
            case "$ORI" in
                L|l|270|CCW)
                    [ "$TX" -le 130 ] && return 0
                    ;;
                *)
                    # Standard Kindle landscape ("R" / 90 deg): bottom bar lies along max physical X
                    MIN_PX=$((PHYS_W - 130))
                    [ "$MIN_PX" -lt 0 ] && MIN_PX=0
                    [ "$TX" -ge "$MIN_PX" ] && return 0
                    ;;
            esac
        fi
    fi
    return 1
}

sleep_turn_delay() {
    if command -v usleep >/dev/null 2>&1; then
        usleep "$PAGE_TURN_DELAY_US"
    fi
}

# Fast Z-order check in a single awk pass (replaces grep|grep|head pipeline)
# Also captures top fullscreen reader geometry into DETECTED_WIN_W / DETECTED_WIN_H.
is_pure_reading_view_fast() {
    READER_STATE_REASON="ok"
    DETECTED_WIN_W=0
    DETECTED_WIN_H=0
    if command -v xwininfo >/dev/null 2>&1; then
        TOP_INFO="$(DISPLAY=:0 xwininfo -root -tree 2>/dev/null | awk '
            /MapState=IsViewable/ && !/has no name/ {
                line = $0
                w = 0; h = 0
                if (match(line, /[0-9]+x[0-9]+\+[0-9]+\+[0-9]+/)) {
                    geo = substr(line, RSTART, RLENGTH)
                    sub(/\+[0-9]+\+[0-9]+$/, "", geo)
                    split(geo, parts, "x")
                    w = parts[1] + 0
                    h = parts[2] + 0
                }
                gsub(/^[[:space:]]+/, "", line)
                print w "|" h "|" substr(line, 1, 160)
                exit
            }
        ')"
        if [ -n "$TOP_INFO" ]; then
            DETECTED_WIN_W="${TOP_INFO%%|*}"
            REST_INFO="${TOP_INFO#*|}"
            DETECTED_WIN_H="${REST_INFO%%|*}"
            TOP_WIN="${REST_INFO#*|}"
        else
            TOP_WIN=""
        fi
        case "$TOP_WIN" in
            *booklet.reader*|*kppReader*|*kfxreader*)
                return 0
                ;;
            *)
                TOP_SHORT="$(printf '%s' "$TOP_WIN" | cut -c1-80)"
                READER_STATE_REASON="top_win=$TOP_SHORT"
                return 1
                ;;
        esac
    fi
    return 1
}

is_reader_app_active() {
    APP="$(get_prop com.lab126.appmgrd activeApp)"
    case "$APP" in
        *reader*|*Reader*|*READER*)
            return 0
            ;;
        *)
            READER_STATE_REASON="app=$APP"
            return 1
            ;;
    esac
}

# Read today's total seconds from upstream reading-time.tsv (read-only)
# Schema: date<TAB>book_id<TAB>seconds<TAB>title
# Prints valid integer 0..86400 and returns 0; returns 1 on unreadable/invalid data.
read_upstream_today_sec() {
    DAY="$1"
    [ -r "$UPSTREAM_TSV" ] || return 1
    VAL="$(awk -F '\t' -v d="$DAY" 'NR>1 && $1==d && $3~/^[0-9]+$/ { s += $3 } END { printf "%d\n", s+0 }' "$UPSTREAM_TSV" 2>/dev/null)" || return 1
    case "$VAL" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$VAL" -le 86400 ] || return 1
    printf '%s\n' "$VAL"
    return 0
}

# Second-precision file signature (mtime:size:inode) so same-minute equal-length updates are detected.
get_upstream_sig() {
    [ -r "$UPSTREAM_TSV" ] || { echo ""; return 0; }

    # 1. GNU / BusyBox stat (-c)
    SIG="$(stat -c '%Y:%s:%i' "$UPSTREAM_TSV" 2>/dev/null || true)"
    case "$SIG" in
        [0-9]*:[0-9]*:[0-9]*)
            printf '%s\n' "$SIG"
            return 0
            ;;
    esac

    # 2. BSD / macOS stat (-f)
    SIG="$(stat -f '%m:%z:%i' "$UPSTREAM_TSV" 2>/dev/null || true)"
    case "$SIG" in
        [0-9]*:[0-9]*:[0-9]*)
            printf '%s\n' "$SIG"
            return 0
            ;;
    esac

    # 3. Last-resort fallback combining ls -l and cksum
    LS_PART="$(ls -l "$UPSTREAM_TSV" 2>/dev/null || true)"
    CK_PART="$(cksum "$UPSTREAM_TSV" 2>/dev/null || true)"
    printf '%s|%s\n' "$LS_PART" "$CK_PART"
}

# Standalone fallback daily storage (used only when upstream TSV is not present)
# Schema: date<TAB>seconds
read_local_today_sec() {
    DAY="$1"
    if [ ! -f "$LOCAL_DAILY_TSV" ]; then
        printf '0\n'
        return 0
    fi
    [ -r "$LOCAL_DAILY_TSV" ] || return 1
    VAL="$(awk -F '\t' -v d="$DAY" 'NR>1 && $1==d && $2~/^[0-9]+$/ { s = $2 } END { printf "%d\n", s+0 }' "$LOCAL_DAILY_TSV" 2>/dev/null)" || return 1
    case "$VAL" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$VAL" -le 86400 ] || return 1
    printf '%s\n' "$VAL"
    return 0
}

# Strict return code: returns 0 ONLY when atomic write + rename succeeded; returns 1 on any failure.
write_local_today_sec() {
    DAY="$1"
    SEC="$2"
    [ -d "$DATA_DIR" ] || return 1
    TMP_FILE="${LOCAL_DAILY_TSV}.tmp.$$"
    if [ ! -f "$LOCAL_DAILY_TSV" ]; then
        if { printf 'date\tseconds\n%s\t%d\n' "$DAY" "$SEC" > "$TMP_FILE"; } 2>/dev/null && \
           mv "$TMP_FILE" "$LOCAL_DAILY_TSV" 2>/dev/null; then
            return 0
        fi
        rm -f "$TMP_FILE" 2>/dev/null || true
        return 1
    fi
    if { awk -F '\t' -v OFS='\t' -v d="$DAY" -v v="$SEC" '
        NR==1 { print $0; next }
        $1==d { print d, v; found=1; next }
        NF>=2 { print $1, $2 }
        END { if (!found) print d, v }
    ' "$LOCAL_DAILY_TSV" > "$TMP_FILE"; } 2>/dev/null && \
       mv "$TMP_FILE" "$LOCAL_DAILY_TSV" 2>/dev/null; then
        return 0
    fi
    rm -f "$TMP_FILE" 2>/dev/null || true
    return 1
}

# Pure shell formatter (zero fork) setting FMT_HM_OUT
format_hm_inplace() {
    MIN="$1"
    if [ "$MIN" -ge 60 ]; then
        H=$((MIN / 60))
        M=$((MIN % 60))
        if [ "$M" -lt 10 ]; then
            FMT_HM_OUT="${H}h 0${M}m"
        else
            FMT_HM_OUT="${H}h ${M}m"
        fi
    else
        FMT_HM_OUT="${MIN}m"
    fi
}

format_hm() {
    format_hm_inplace "$1"
    printf '%s' "$FMT_HM_OUT"
}

# Estimate rendered pixel width of HUD string in pure POSIX awk (works under LC_ALL=C busybox awk)
# Accurately handles strings with or without middle dot "·" (e.g. standard / today_only / session_only).
estimate_hud_width() {
    STR="$1"
    PX="$ACTIVE_FONT_PX"
    case "$PX" in ''|*[!0-9]*) PX=23 ;; esac
    LANG_CODE="$ACTIVE_LANG"
    LC_ALL=C awk -v s="$STR" -v px="$PX" -v lang="$LANG_CODE" 'BEGIN {
        w = 0
        non_ascii_bytes = 0
        dot_count = 0
        tmp = s
        while ((pos = index(tmp, "\302\267")) > 0) {
            dot_count++
            tmp = substr(tmp, pos + 2)
        }
        n = length(s)
        for (i = 1; i <= n; i++) {
            c = substr(s, i, 1)
            if (c == " ") {
                w += 0.30 * px
            } else if (c == "1" || c == "i" || c == "l" || c == "I" || c == "|") {
                w += 0.44 * px
            } else if (c ~ /[mwMW]/) {
                w += 0.78 * px
            } else if (c ~ /[A-Z]/) {
                w += 0.68 * px
            } else if (c ~ /[0-9]/) {
                w += (lang == "en" ? 0.60 : 0.68) * px
            } else if (c ~ /[a-z]/) {
                w += 0.56 * px
            } else if (c ~ /[[:print:]]/) {
                w += 0.50 * px
            } else {
                non_ascii_bytes++
            }
        }
        # Each UTF-8 middle dot "·" is 2 bytes (~0.48*px); remaining non-ASCII bytes are 3-byte CJK chars (~1.02*px)
        if (dot_count > 0) {
            w += dot_count * 0.48 * px
            non_ascii_bytes -= dot_count * 2
        }
        if (non_ascii_bytes > 0) {
            cjk_chars = non_ascii_bytes / 3.0
            w += cjk_chars * 1.02 * px
        }
        printf "%d\n", int(w + 0.5)
    }'
}

build_hud_strings() {
    T_SEC="$1"
    S_SEC="$2"
    case "$T_SEC" in ''|*[!0-9]*) T_SEC=0 ;; esac
    case "$S_SEC" in ''|*[!0-9]*) S_SEC=0 ;; esac
    # Hard sanity clamp: never allow epoch-sized or corrupt numbers (>24h/day)
    [ "$T_SEC" -gt 86400 ] && T_SEC=86400
    [ "$S_SEC" -gt 86400 ] && S_SEC=86400
    T_MIN=$((T_SEC / 60))
    S_MIN=$((S_SEC / 60))

    CACHE_KEY="${T_MIN}|${S_MIN}|${ACTIVE_LANG}|${ACTIVE_FONT_PX}|${LABEL_TODAY_ZH}|${LABEL_SESSION_ZH}|${LABEL_TODAY_EN}|${LABEL_SESSION_EN}"
    if [ "$CACHE_KEY" = "$LAST_BUILD_CACHE_KEY" ]; then
        return 0
    fi

    format_hm_inplace "$T_MIN"
    T_STR="$FMT_HM_OUT"
    format_hm_inplace "$S_MIN"
    S_STR="$FMT_HM_OUT"

    if [ "$ACTIVE_LANG" = "en" ]; then
        HUD_TEXT="${LABEL_TODAY_EN} ${T_STR} · ${LABEL_SESSION_EN} ${S_STR}"
    else
        HUD_TEXT="${LABEL_TODAY_ZH} ${T_STR} · ${LABEL_SESSION_ZH} ${S_STR}"
    fi
    HUD_TEXT_FALLBACK="${LABEL_TODAY_EN} ${T_STR} | ${LABEL_SESSION_EN} ${S_STR}"

    HUD_EST_W="$(estimate_hud_width "$HUD_TEXT")"
    case "$HUD_EST_W" in ''|*[!0-9]*) HUD_EST_W=0 ;; esac
    LAST_BUILD_CACHE_KEY="$CACHE_KEY"
}

write_runtime_env() {
    mkdir -p "$RUN_DIR" 2>/dev/null || true
    T_ESC="$(printf '%s' "$HUD_TEXT" | sed "s/'/'\\\\''/g")"
    F_ESC="$(printf '%s' "$HUD_TEXT_FALLBACK" | sed "s/'/'\\\\''/g")"
    {
        printf "HUD_TEXT='%s'\n" "$T_ESC"
        printf "HUD_TEXT_FALLBACK='%s'\n" "$F_ESC"
        printf "HUD_EST_W=%s\n" "${HUD_EST_W:-0}"
        printf "SCREEN_W=%s\n" "$SCREEN_W"
        printf "SCREEN_H=%s\n" "$SCREEN_H"
        printf "SCREEN_ORIENT='%s'\n" "${SCREEN_ORIENT:-U}"
        printf "BOT_Y=%s\n" "$BOT_Y"
        printf "ACTIVE_BOT_H=%s\n" "$ACTIVE_BOT_H"
        printf "ACTIVE_BOT_BOTTOM_MARGIN=%s\n" "$ACTIVE_BOT_BOTTOM_MARGIN"
        printf "ACTIVE_FONT_PX=%s\n" "$ACTIVE_FONT_PX"
        printf "EFFECTIVE_SIDE_MARGIN=%s\n" "$EFFECTIVE_SIDE_MARGIN"
    } > "${RUNTIME_ENV}.tmp" 2>/dev/null && \
        mv "${RUNTIME_ENV}.tmp" "$RUNTIME_ENV" 2>/dev/null || rm -f "${RUNTIME_ENV}.tmp" 2>/dev/null || true
}

# Localized clear of the previous HUD's own centered bounding box (used when text shrinks or hides)
clear_footer_hud_rect() {
    PREV_W="$1"
    [ -x "$FBINK" ] || return 0
    case "$PREV_W" in ''|*[!0-9]*) return 0 ;; esac
    [ "$PREV_W" -gt 0 ] || return 0

    CLR_W=$((PREV_W + 24))
    MAX_W=$((SCREEN_W - 2 * EFFECTIVE_SIDE_MARGIN))
    [ "$MAX_W" -gt 0 ] && [ "$CLR_W" -gt "$MAX_W" ] && CLR_W="$MAX_W"
    CLR_L=$(((SCREEN_W - CLR_W) / 2))
    [ "$CLR_L" -lt 0 ] && CLR_L=0

    "$FBINK" -q -B WHITE -W "$WAVEFORM" \
        -k "top=${BOT_Y},left=${CLR_L},width=${CLR_W},height=${ACTIVE_BOT_H}" >/dev/null 2>&1 || true
}

draw_footer_hud() {
    TEXT_PRIMARY="$1"
    TEXT_FALLBACK="$2"

    [ -n "$TEXT_PRIMARY" ] || return 0
    [ -x "$FBINK" ] || return 1

    PAD_MODE="${HUD_PADDING:-VERTICAL}"
    case "$PAD_MODE" in
        VERTICAL|VERT|BOTH|FULL|HORIZONTAL|HORI|NONE|NO) ;;
        *) PAD_MODE="VERTICAL" ;;
    esac

    if [ -n "$HUD_FONT" ] && [ -f "$HUD_FONT" ]; then
        ERR="$("$FBINK" -q -m -C BLACK -B WHITE -W "$WAVEFORM" \
            -t "regular=${HUD_FONT},px=${ACTIVE_FONT_PX},top=${BOT_Y},bottom=${ACTIVE_BOT_BOTTOM_MARGIN},left=${EFFECTIVE_SIDE_MARGIN},right=${EFFECTIVE_SIDE_MARGIN},padding=${PAD_MODE}" \
            "$TEXT_PRIMARY" 2>&1)"
        RC=$?
        [ "$RC" -ne 0 ] && log_msg "fbink err rc=$RC ($ERR)"
        return "$RC"
    else
        "$FBINK" -q -m -p -y -1 -C BLACK -B WHITE -W "$WAVEFORM" "$TEXT_FALLBACK" >/dev/null 2>&1
    fi
}

draw_from_runtime_env() {
    [ -r "$RUNTIME_ENV" ] || return 1
    . "$RUNTIME_ENV"
    read_hud_hidden
    [ "$HUD_HIDDEN" -eq 1 ] && return 0
    [ -n "$HUD_TEXT" ] || return 1
    draw_footer_hud "$HUD_TEXT" "$HUD_TEXT_FALLBACK"
}

show_toast() {
    [ "$ENABLE_TOAST" = "1" ] || return 0
    MSG_ZH="$1"
    MSG_EN="${2:-$1}"
    [ -x "$FBINK" ] || return 0

    if [ "$ACTIVE_LANG" = "en" ]; then
        MSG="$MSG_EN"
    else
        MSG="$MSG_ZH"
    fi

    if [ -n "$HUD_FONT" ] && [ -f "$HUD_FONT" ]; then
        "$FBINK" -q -m -C BLACK -B WHITE -W DU \
            -t "regular=${HUD_FONT},px=${ACTIVE_FONT_PX},top=${BOT_Y},bottom=${ACTIVE_BOT_BOTTOM_MARGIN},left=${EFFECTIVE_SIDE_MARGIN},right=${EFFECTIVE_SIDE_MARGIN},padding=VERTICAL" \
            "$MSG" >/dev/null 2>&1 || true
    else
        "$FBINK" -q -m -p -y -1 -C BLACK -B WHITE -W DU "$MSG_EN" >/dev/null 2>&1 || true
    fi
}
