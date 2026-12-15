#!/bin/sh
# Kindle Reading HUD v1.2.1 - Shared library (POSIX sh for Kindle busybox)

PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"
export PATH

EXT_DIR="/mnt/us/extensions/reading-hud"
DATA_DIR="/mnt/us/reading-hud"
CONF_FILE="$DATA_DIR/config.conf"
LOCAL_DAILY_TSV="$DATA_DIR/daily.tsv"
HUD_LOG="$DATA_DIR/hud.log"
FBINK="/mnt/us/libkh/bin/fbink"

# High-frequency runtime files live in RAM (/tmp) to protect eMMC flash & speed up redraws
RUN_DIR="/tmp/reading-hud"
PID_FILE="$RUN_DIR/daemon.pid"
TOUCH_PID_FILE="$RUN_DIR/touch.pid"
RUNTIME_ENV="$RUN_DIR/runtime.env"
LAST_TOUCH_FILE="$RUN_DIR/last_touch.ts"

# Built-in defaults (overridden by /mnt/us/reading-hud/config.conf)
FONT_PATH="/usr/java/lib/fonts/STHeitiBold.ttf"
FONT_PX=23
BOT_H=36
BOT_BOTTOM_MARGIN=10
SIDE_MARGIN=120
HUD_PADDING="VERTICAL"
WAVEFORM="GL16"
PAGE_TURN_DELAY_US=260000
UPSTREAM_TSV="/mnt/us/reading-time/reading-time.tsv"
IDLE_PAUSE_SEC=300
SESSION_RESET_SEC=600
ENABLE_TOAST=1

ensure_dirs() {
    mkdir -p "$RUN_DIR" 2>/dev/null || true
    [ -d "/mnt/us" ] && mkdir -p "$DATA_DIR" 2>/dev/null || true
}

load_config() {
    if [ -r "$CONF_FILE" ]; then
        . "$CONF_FILE"
    fi
}

log_msg() {
    [ -d "$DATA_DIR" ] || return 0
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >> "$HUD_LOG" 2>/dev/null || true
}

rotate_log_if_needed() {
    [ -f "$HUD_LOG" ] || return 0
    LINES="$(wc -l < "$HUD_LOG" 2>/dev/null || echo 0)"
    if [ "$LINES" -gt 400 ] 2>/dev/null; then
        tail -n 150 "$HUD_LOG" > "$HUD_LOG.tmp" 2>/dev/null && mv "$HUD_LOG.tmp" "$HUD_LOG" 2>/dev/null || true
    fi
}

get_prop() {
    lipc-get-prop "$1" "$2" 2>/dev/null
}

init_screen_metrics() {
    SCREEN_W=1072
    SCREEN_H=1448
    if command -v xwininfo >/dev/null 2>&1; then
        XROOT="$(DISPLAY=:0 xwininfo -root 2>/dev/null)"
        XW="$(printf '%s\n' "$XROOT" | awk '/Width:/{print $2; exit}')"
        XH="$(printf '%s\n' "$XROOT" | awk '/Height:/{print $2; exit}')"
        [ -n "$XW" ] && [ "$XW" -gt 100 ] 2>/dev/null && SCREEN_W="$XW"
        [ -n "$XH" ] && [ "$XH" -gt 100 ] 2>/dev/null && SCREEN_H="$XH"
    fi
    BOT_Y=$((SCREEN_H - BOT_H - BOT_BOTTOM_MARGIN))
    [ "$BOT_Y" -lt 0 ] && BOT_Y=0

    # Clamp SIDE_MARGIN so narrow screens (600px / 758px) keep >= 360px single-line width
    EFFECTIVE_SIDE_MARGIN="$SIDE_MARGIN"
    case "$EFFECTIVE_SIDE_MARGIN" in ''|*[!0-9]*) EFFECTIVE_SIDE_MARGIN=120 ;; esac
    MAX_SAFE_MARGIN=$(((SCREEN_W - 360) / 2))
    [ "$MAX_SAFE_MARGIN" -lt 20 ] && MAX_SAFE_MARGIN=20
    [ "$EFFECTIVE_SIDE_MARGIN" -gt "$MAX_SAFE_MARGIN" ] && EFFECTIVE_SIDE_MARGIN="$MAX_SAFE_MARGIN"
}

resolve_cjk_font() {
    CJK_FONT=""
    if [ -n "$FONT_PATH" ] && [ -f "$FONT_PATH" ]; then
        CJK_FONT="$FONT_PATH"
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
            CJK_FONT="$candidate"
            return 0
        fi
    done
    return 1
}

find_touch_device() {
    TOUCH_DEV=""
    if [ -r /proc/bus/input/devices ]; then
        TOUCH_DEV="$(awk '
            BEGIN { RS=""; IGNORECASE=1 }
            /touch|goodix|cyttsp|zforce|fts|synaptics|elan|mxt|pt_mt|ilitek|novatek/ {
                if (match($0, /event[0-9]+/)) {
                    print "/dev/input/" substr($0, RSTART, RLENGTH)
                    exit
                }
            }
        ' /proc/bus/input/devices 2>/dev/null)"
    fi
}

sleep_turn_delay() {
    if command -v usleep >/dev/null 2>&1; then
        usleep "$PAGE_TURN_DELAY_US"
    fi
}

# Fast Z-order check: top MapState=IsViewable named window must be native reader
is_pure_reading_view_fast() {
    READER_STATE_REASON="ok"
    if command -v xwininfo >/dev/null 2>&1; then
        TOP_WIN="$(DISPLAY=:0 xwininfo -root -tree 2>/dev/null | grep 'MapState=IsViewable' | grep -v 'has no name' | head -n 1)"
        case "$TOP_WIN" in
            *booklet.reader*|*kppReader*|*kfxreader*)
                return 0
                ;;
            *)
                TOP_SHORT="$(printf '%s' "$TOP_WIN" | sed 's/^[[:space:]]*//' | cut -c1-80)"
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

get_upstream_sig() {
    if [ -r "$UPSTREAM_TSV" ]; then
        ls -l "$UPSTREAM_TSV" 2>/dev/null
    else
        echo ""
    fi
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

write_local_today_sec() {
    DAY="$1"
    SEC="$2"
    [ -d "$DATA_DIR" ] || return 0
    if [ ! -f "$LOCAL_DAILY_TSV" ]; then
        printf 'date\tseconds\n%s\t%d\n' "$DAY" "$SEC" > "$LOCAL_DAILY_TSV.tmp" 2>/dev/null && \
            mv "$LOCAL_DAILY_TSV.tmp" "$LOCAL_DAILY_TSV" 2>/dev/null || true
        return 0
    fi
    awk -F '\t' -v OFS='\t' -v d="$DAY" -v v="$SEC" '
        NR==1 { print $0; next }
        $1==d { print d, v; found=1; next }
        NF>=2 { print $1, $2 }
        END { if (!found) print d, v }
    ' "$LOCAL_DAILY_TSV" > "$LOCAL_DAILY_TSV.tmp" 2>/dev/null && \
        mv "$LOCAL_DAILY_TSV.tmp" "$LOCAL_DAILY_TSV" 2>/dev/null || true
}

format_hm() {
    MIN="$1"
    if [ "$MIN" -ge 60 ]; then
        H=$((MIN / 60))
        M=$((MIN % 60))
        printf '%dh %02dm' "$H" "$M"
    else
        printf '%dm' "$MIN"
    fi
}

# Estimate rendered pixel width of "今日 ${T_STR} · 本次 ${S_STR}" in pure POSIX awk
# Fixed CJK + dot + spaces ("今日  · 本次 ") ~= 5.55 * FONT_PX
# ASCII part (T_STR + S_STR): '1' ~= 0.58 * FONT_PX, space ~= 0.32 * FONT_PX, other ~= 0.72 * FONT_PX
estimate_hud_width() {
    ASCII_PART="$1"
    PX="$FONT_PX"
    case "$PX" in ''|*[!0-9]*) PX=23 ;; esac
    awk -v s="$ASCII_PART" -v px="$PX" 'BEGIN {
        w = 5.55 * px
        n = length(s)
        for (i = 1; i <= n; i++) {
            c = substr(s, i, 1)
            if (c == " ") w += 0.32 * px
            else if (c == "1") w += 0.58 * px
            else w += 0.72 * px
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
    T_STR="$(format_hm "$T_MIN")"
    S_STR="$(format_hm "$S_MIN")"
    HUD_TEXT_ZH="今日 ${T_STR} · 本次 ${S_STR}"
    HUD_TEXT_EN="Today ${T_STR} | Sess ${S_STR}"
    HUD_EST_W="$(estimate_hud_width "${T_STR}${S_STR}")"
    case "$HUD_EST_W" in ''|*[!0-9]*) HUD_EST_W=0 ;; esac
}

write_runtime_env() {
    mkdir -p "$RUN_DIR" 2>/dev/null || true
    printf "HUD_TEXT_ZH='%s'\nHUD_TEXT_EN='%s'\n" "$HUD_TEXT_ZH" "$HUD_TEXT_EN" > "$RUNTIME_ENV.tmp" 2>/dev/null && \
        mv "$RUNTIME_ENV.tmp" "$RUNTIME_ENV" 2>/dev/null || true
}

# Localized clear of the previous HUD's own centered bounding box (used only when text shrinks in-place)
clear_footer_hud_rect() {
    PREV_W="$1"
    [ -x "$FBINK" ] || return 0
    case "$PREV_W" in ''|*[!0-9]*) return 0 ;; esac
    [ "$PREV_W" -gt 0 ] || return 0

    CLR_W=$((PREV_W + 20))
    MAX_W=$((SCREEN_W - 2 * EFFECTIVE_SIDE_MARGIN))
    [ "$MAX_W" -gt 0 ] && [ "$CLR_W" -gt "$MAX_W" ] && CLR_W="$MAX_W"
    CLR_L=$(((SCREEN_W - CLR_W) / 2))
    [ "$CLR_L" -lt 0 ] && CLR_L=0

    "$FBINK" -q -B WHITE -W "$WAVEFORM" \
        -k "top=${BOT_Y},left=${CLR_L},width=${CLR_W},height=${BOT_H}" >/dev/null 2>&1 || true
}

draw_footer_hud() {
    TEXT_ZH="$1"
    TEXT_EN="$2"

    [ -x "$FBINK" ] || return 1

    PAD_MODE="${HUD_PADDING:-VERTICAL}"
    case "$PAD_MODE" in
        VERTICAL|VERT|BOTH|FULL|HORIZONTAL|HORI|NONE|NO) ;;
        *) PAD_MODE="VERTICAL" ;;
    esac

    if [ -n "$CJK_FONT" ] && [ -f "$CJK_FONT" ]; then
        ERR="$("$FBINK" -q -m -C BLACK -B WHITE -W "$WAVEFORM" \
            -t "regular=${CJK_FONT},px=${FONT_PX},top=${BOT_Y},bottom=${BOT_BOTTOM_MARGIN},left=${EFFECTIVE_SIDE_MARGIN},right=${EFFECTIVE_SIDE_MARGIN},padding=${PAD_MODE}" \
            "$TEXT_ZH" 2>&1)"
        RC=$?
        [ "$RC" -ne 0 ] && log_msg "fbink err rc=$RC ($ERR)"
        return "$RC"
    else
        "$FBINK" -q -m -p -y -1 -C BLACK -B WHITE -W "$WAVEFORM" "$TEXT_EN" >/dev/null 2>&1
    fi
}

draw_from_runtime_env() {
    [ -r "$RUNTIME_ENV" ] || return 1
    . "$RUNTIME_ENV"
    [ -n "$HUD_TEXT_ZH" ] || return 1
    draw_footer_hud "$HUD_TEXT_ZH" "$HUD_TEXT_EN"
}

show_toast() {
    [ "$ENABLE_TOAST" = "1" ] || return 0
    MSG="$1"
    if [ -x "$FBINK" ]; then
        "$FBINK" -q -m -p -y -1 -C BLACK -B WHITE -W DU "$MSG" >/dev/null 2>&1
    fi
}
