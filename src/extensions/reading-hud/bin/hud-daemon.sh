#!/bin/sh
# Kindle Reading HUD v1.3.0 - Background Daemon
# Features:
#   - Read-only integration with /mnt/us/reading-time/reading-time.tsv (live delta + monotonic reconcile)
#   - Automatic standalone fallback (/mnt/us/reading-hud/daily.tsv) with strict write-failure & midnight retry
#   - USB-remount guard (never resets counters if /mnt/us is temporarily unmounted)
#   - Same-day monotonic guard (today never regresses or drops below same-day session)
#   - Independent session timer with configurable leave/sleep reset & touch-gated idle auto-pause
#   - Tap bottom-center HUD text to toggle hide/show in-place (portrait & landscape; timing keeps running)
#   - Dynamic portrait/landscape layout recalculation with post-reflow redraw
#   - Orphan-free touch-event watcher with auto-recovery + low-overhead interruptible main loop
#   - Zero-CPU sleep via lipc-wait-event during screensaver/suspend

. "${HUD_EXT_DIR:-/mnt/us/extensions/reading-hud}/bin/hud-lib.sh"

ensure_dirs
load_config
rotate_log_if_needed

case "${READ_POLL_SEC:-2}" in ''|*[!0-9]*|0) READ_POLL_SEC=2 ;; esac
case "${UPSTREAM_POLL_SEC:-5}" in ''|*[!0-9]*) UPSTREAM_POLL_SEC=5 ;; esac

SLEEP_PID=""

interruptible_sleep() {
    sleep "$1" &
    SLEEP_PID="$!"
    wait "$SLEEP_PID" 2>/dev/null || true
    SLEEP_PID=""
}

interruptible_lipc_wait() {
    lipc-wait-event -s 600 com.lab126.powerd outOfScreenSaver >/dev/null 2>&1 &
    SLEEP_PID="$!"
    wait "$SLEEP_PID" 2>/dev/null || true
    SLEEP_PID=""
}

is_touch_watcher_alive() {
    if [ -r "$TOUCH_PID_FILE" ]; then
        TPID=""
        IFS= read -r TPID < "$TOUCH_PID_FILE" 2>/dev/null || true
        if [ -n "$TPID" ] && kill -0 "$TPID" 2>/dev/null; then
            return 0
        fi
    fi
    return 1
}

stop_touch_watcher() {
    if [ -r "$TOUCH_PID_FILE" ]; then
        TPID=""
        IFS= read -r TPID < "$TOUCH_PID_FILE" 2>/dev/null || true
        if [ -n "$TPID" ]; then
            kill "$TPID" 2>/dev/null || true
            # Give trap handler a brief moment to terminate child dd cleanly
            w_i=0
            while [ "$w_i" -lt 4 ] && kill -0 "$TPID" 2>/dev/null; do
                usleep 50000 2>/dev/null || sleep 1
                w_i=$((w_i + 1))
            done
            kill -0 "$TPID" 2>/dev/null && kill -9 "$TPID" 2>/dev/null || true
        fi
        rm -f "$TOUCH_PID_FILE" "$RUN_DIR/touch.chunk"
    fi
}

start_touch_watcher() {
    [ -n "$TOUCH_DEV" ] && [ -r "$TOUCH_DEV" ] || return 1
    if is_touch_watcher_alive; then
        return 0
    fi
    (
        exec 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- 2>/dev/null
        # Keep touchscreen fd 3 open persistently so kernel evdev never drops taps during redraw delays
        exec 3< "$TOUCH_DEV" || exit 1
        DD_PID=""
        CHUNK_FILE="$RUN_DIR/touch.chunk"
        cleanup_watcher() {
            trap - INT TERM HUP EXIT
            [ -n "$DD_PID" ] && kill "$DD_PID" 2>/dev/null || true
            exec 3<&- 2>/dev/null || true
            rm -f "$CHUNK_FILE" 2>/dev/null || true
            exit 0
        }
        trap cleanup_watcher INT TERM HUP EXIT

        TAP_START_X=-1
        TAP_START_Y=-1
        TAP_START_TS=0
        TAP_END_X=-1
        TAP_END_Y=-1
        LAST_TOGGLE_TS=0

        while [ -r "$TOUCH_DEV" ]; do
            if [ "${TAP_FOOTER_HIDE:-1}" = "1" ] && [ -n "$TOUCH_UNPACKER" ]; then
                dd of="$CHUNK_FILE" bs=4096 count=1 <&3 >/dev/null 2>&1 &
                DD_PID="$!"
                wait "$DD_PID" 2>/dev/null
                W_RC=$?
                DD_PID=""
                [ "$W_RC" -eq 0 ] || break
                [ -s "$CHUNK_FILE" ] || break

                TS_NOW="$(date +%s)"
                printf '%s\n' "$TS_NOW" > "$LAST_TOUCH_FILE" 2>/dev/null

                # Discard stale incomplete down coordinates older than 1s (e.g. left over from menu close)
                if [ "$TAP_START_TS" -gt 0 ] && [ $((TS_NOW - TAP_START_TS)) -gt 1 ]; then
                    TAP_START_X=-1
                    TAP_START_Y=-1
                    TAP_END_X=-1
                    TAP_END_Y=-1
                    TAP_START_TS=0
                fi

                set -- $(unpack_touch_chunk < "$CHUNK_FILE")
                DX="${1:--1}"; DY="${2:--1}"; UX="${3:--1}"; UY="${4:--1}"; HAS_DOWN="${5:-0}"; HAS_UP="${6:-0}"
                if [ "$DX" -ge 0 ] && [ "$TAP_START_X" -lt 0 ]; then
                    TAP_START_X="$DX"
                    TAP_START_TS="$TS_NOW"
                fi
                if [ "$DY" -ge 0 ] && [ "$TAP_START_Y" -lt 0 ]; then
                    TAP_START_Y="$DY"
                    TAP_START_TS="$TS_NOW"
                fi
                [ "$UX" -ge 0 ] && TAP_END_X="$UX"
                [ "$UY" -ge 0 ] && TAP_END_Y="$UY"

                # Wait for finger-up packet before deciding tap vs page-turn
                if [ "$HAS_UP" -ne 1 ]; then
                    continue
                fi

                # Fallback if single-packet tap only had end coordinates
                [ "$TAP_START_X" -lt 0 ] && TAP_START_X="$TAP_END_X"
                [ "$TAP_START_Y" -lt 0 ] && TAP_START_Y="$TAP_END_Y"

                [ -r "$RUNTIME_ENV" ] && . "$RUNTIME_ENV"

                IS_SMALL_TAP=0
                if [ "$TAP_START_X" -ge 0 ] && [ "$TAP_START_Y" -ge 0 ] && [ "$TAP_END_X" -ge 0 ] && [ "$TAP_END_Y" -ge 0 ]; then
                    MDX=$((TAP_END_X - TAP_START_X)); [ "$MDX" -lt 0 ] && MDX=$((-MDX))
                    MDY=$((TAP_END_Y - TAP_START_Y)); [ "$MDY" -lt 0 ] && MDY=$((-MDY))
                    [ "$MDX" -le 90 ] && [ "$MDY" -le 90 ] && IS_SMALL_TAP=1
                fi

                HIT_FOOTER=0
                if [ "$IS_SMALL_TAP" -eq 1 ] && [ $((TS_NOW - LAST_TOGGLE_TS)) -ge 1 ]; then
                    if is_footer_tap_hit "$TAP_END_X" "$TAP_END_Y" "$SCREEN_W" "$SCREEN_H" "${SCREEN_ORIENT:-R}"; then
                        HIT_FOOTER=1
                    fi
                fi

                TAP_START_X=-1
                TAP_START_Y=-1
                TAP_START_TS=0
                TAP_END_X=-1
                TAP_END_Y=-1

                if [ "$HIT_FOOTER" -eq 1 ]; then
                    LAST_TOGGLE_TS="$TS_NOW"
                    read_hud_hidden
                    if [ "$HUD_HIDDEN" -eq 0 ]; then
                        set_hud_hidden 1
                        log_msg "tap-footer -> hidden (screen=${SCREEN_W}x${SCREEN_H})"
                        usleep 120000 2>/dev/null || true
                        if is_pure_reading_view_fast; then
                            [ -r "$RUNTIME_ENV" ] && . "$RUNTIME_ENV"
                            clear_footer_hud_rect "${HUD_EST_W:-260}"
                        fi
                    else
                        set_hud_hidden 0
                        log_msg "tap-footer -> shown (screen=${SCREEN_W}x${SCREEN_H})"
                        usleep 100000 2>/dev/null || true
                        if is_pure_reading_view_fast; then
                            draw_from_runtime_env
                        fi
                    fi
                else
                    read_hud_hidden
                    if [ "$HUD_HIDDEN" -eq 0 ]; then
                        sleep_turn_delay
                        if is_pure_reading_view_fast; then
                            draw_from_runtime_env
                        fi
                    fi
                fi
            else
                dd bs=4096 count=1 <&3 >/dev/null 2>&1 &
                DD_PID="$!"
                wait "$DD_PID" 2>/dev/null
                W_RC=$?
                DD_PID=""
                [ "$W_RC" -eq 0 ] || break
                date +%s > "$LAST_TOUCH_FILE" 2>/dev/null
                read_hud_hidden
                if [ "$HUD_HIDDEN" -eq 0 ]; then
                    sleep_turn_delay
                    if is_pure_reading_view_fast; then
                        draw_from_runtime_env
                    fi
                fi
                usleep 150000 2>/dev/null || true
            fi
        done
    ) </dev/null >/dev/null 2>&1 &
    echo "$!" > "$TOUCH_PID_FILE"
    return 0
}

sync_today_source() {
    CUR_DAY="$1"
    CUR_TS="${2:-0}"

    # Guard: if /mnt/us is temporarily unmounted (USB storage mode or remount window),
    # never switch source mode or zero out counters.
    [ -d "$EXT_DIR" ] || return 0

    DAY_CHANGED=0
    if [ -n "$TRACKED_DAY" ] && [ "$CUR_DAY" != "$TRACKED_DAY" ]; then
        DAY_CHANGED=1
    fi

    # Throttle repeated stat/ls checks on upstream TSV unless initializing or crossing midnight
    if [ -n "$SOURCE_MODE" ] && [ "$DAY_CHANGED" -eq 0 ] && [ "$UPSTREAM_POLL_SEC" -gt 0 ]; then
        if [ $((CUR_TS - LAST_UPSTREAM_CHECK_TS)) -lt "$UPSTREAM_POLL_SEC" ]; then
            return 0
        fi
    fi
    LAST_UPSTREAM_CHECK_TS="$CUR_TS"

    SIG="$(get_upstream_sig)"
    if [ -n "$SIG" ]; then
        if [ "$SOURCE_MODE" != "upstream" ] || [ "$DAY_CHANGED" -eq 1 ] || [ "$SIG" != "$UPSTREAM_SIG" ]; then
            NEW_BASE="$(read_upstream_today_sec "$CUR_DAY")" || return 0
            if [ "$DAY_CHANGED" -eq 1 ]; then
                TODAY_HIGH_WATER_SEC=0
                LOCAL_DELTA_SEC=0
            elif [ "$SOURCE_MODE" = "upstream" ]; then
                # Upstream just flushed: align base cleanly and reset local delta
                LOCAL_DELTA_SEC=0
            else
                # Switched from standalone -> upstream on the same day:
                # keep high water mark so display never drops backwards
                LOCAL_DELTA_SEC=0
            fi
            BASE_TODAY_SEC="$NEW_BASE"
            UPSTREAM_SIG="$SIG"
            TRACKED_DAY="$CUR_DAY"
            if [ "$SOURCE_MODE" != "upstream" ]; then
                SOURCE_MODE="upstream"
                log_msg "data source -> upstream TSV (day=$CUR_DAY base=${BASE_TODAY_SEC}s hw=${TODAY_HIGH_WATER_SEC}s)"
            fi
        fi
    else
        if [ "$SOURCE_MODE" != "standalone" ] || [ "$DAY_CHANGED" -eq 1 ]; then
            if [ "$SOURCE_MODE" = "standalone" ] && [ -n "$TRACKED_DAY" ] && [ "$LOCAL_DIRTY" -eq 1 ]; then
                PREV_SAVE=$((BASE_TODAY_SEC + LOCAL_DELTA_SEC))
                [ "$PREV_SAVE" -lt "$TODAY_HIGH_WATER_SEC" ] && PREV_SAVE="$TODAY_HIGH_WATER_SEC"
                if write_local_today_sec "$TRACKED_DAY" "$PREV_SAVE"; then
                    LOCAL_DIRTY=0
                    if [ "$PENDING_SAVE_DAY" = "$TRACKED_DAY" ]; then
                        PENDING_SAVE_DAY=""
                        PENDING_SAVE_SEC=0
                    fi
                else
                    PENDING_SAVE_DAY="$TRACKED_DAY"
                    PENDING_SAVE_SEC="$PREV_SAVE"
                    LOCAL_DIRTY=0
                    log_msg "warn: failed to save previous day daily.tsv (day=$TRACKED_DAY total=${PREV_SAVE}s); queued for retry"
                fi
            fi
            NEW_BASE="$(read_local_today_sec "$CUR_DAY")" || return 0
            if [ "$DAY_CHANGED" -eq 1 ]; then
                TODAY_HIGH_WATER_SEC=0
            fi
            BASE_TODAY_SEC="$NEW_BASE"
            LOCAL_DELTA_SEC=0
            UPSTREAM_SIG=""
            TRACKED_DAY="$CUR_DAY"
            if [ "$SOURCE_MODE" != "standalone" ]; then
                SOURCE_MODE="standalone"
                log_msg "data source -> standalone daily.tsv (day=$CUR_DAY base=${BASE_TODAY_SEC}s)"
            fi
        fi
    fi
}

flush_standalone_if_dirty() {
    [ -d "$DATA_DIR" ] || return 1
    FLUSH_RC=0

    # Retry any unsaved previous-day total queued across a failed midnight rollover
    if [ -n "$PENDING_SAVE_DAY" ] && [ "$PENDING_SAVE_SEC" -gt 0 ]; then
        if write_local_today_sec "$PENDING_SAVE_DAY" "$PENDING_SAVE_SEC"; then
            log_msg "recovered pending daily.tsv (day=$PENDING_SAVE_DAY total=${PENDING_SAVE_SEC}s)"
            PENDING_SAVE_DAY=""
            PENDING_SAVE_SEC=0
        else
            log_msg "warn: retry failed for pending daily.tsv (day=$PENDING_SAVE_DAY total=${PENDING_SAVE_SEC}s)"
            FLUSH_RC=1
        fi
    fi

    if [ "$SOURCE_MODE" = "standalone" ] && [ "$LOCAL_DIRTY" -eq 1 ] && [ -n "$TRACKED_DAY" ]; then
        TOTAL_SAVE=$((BASE_TODAY_SEC + LOCAL_DELTA_SEC))
        [ "$TOTAL_SAVE" -lt "$TODAY_HIGH_WATER_SEC" ] && TOTAL_SAVE="$TODAY_HIGH_WATER_SEC"
        if write_local_today_sec "$TRACKED_DAY" "$TOTAL_SAVE"; then
            BASE_TODAY_SEC="$TOTAL_SAVE"
            LOCAL_DELTA_SEC=0
            LOCAL_DIRTY=0
            LAST_FLUSH_TS="$(date +%s)"
        else
            log_msg "warn: failed to save daily.tsv (day=$TRACKED_DAY total=${TOTAL_SAVE}s); keeping dirty flag"
            FLUSH_RC=1
        fi
    fi
    return "$FLUSH_RC"
}

compute_today_total() {
    CUR_DAY="$1"
    RAW_TODAY=$((BASE_TODAY_SEC + LOCAL_DELTA_SEC))
    # Monotonic same-day invariant: never regress backwards within the same calendar day
    if [ "$RAW_TODAY" -lt "$TODAY_HIGH_WATER_SEC" ]; then
        RAW_TODAY="$TODAY_HIGH_WATER_SEC"
    else
        TODAY_HIGH_WATER_SEC="$RAW_TODAY"
    fi
    # Same-day session can never exceed today's total
    if [ "$SESSION_START_DAY" = "$CUR_DAY" ] && [ "$RAW_TODAY" -lt "$SESSION_SEC" ]; then
        RAW_TODAY="$SESSION_SEC"
        TODAY_HIGH_WATER_SEC="$RAW_TODAY"
    fi
    TODAY_TOTAL="$RAW_TODAY"
}

cleanup_exit() {
    trap - INT TERM HUP EXIT
    [ -n "$SLEEP_PID" ] && kill "$SLEEP_PID" 2>/dev/null || true
    SLEEP_PID=""
    stop_touch_watcher

    # Settle any elapsed reading seconds since the last loop tick before flushing
    if [ "$LEAVE_SINCE" -eq 0 ] && [ "$IDLE_PAUSED" -eq 0 ] && [ "$IN_PURE_VIEW" -eq 1 ]; then
        EXIT_NOW="$(date +%s)"
        EXIT_DELTA=$((EXIT_NOW - LAST_TICK_TS))
        if [ "$EXIT_DELTA" -gt 0 ] && [ "$EXIT_DELTA" -le 60 ]; then
            LOCAL_DELTA_SEC=$((LOCAL_DELTA_SEC + EXIT_DELTA))
            SESSION_SEC=$((SESSION_SEC + EXIT_DELTA))
            [ "$SOURCE_MODE" = "standalone" ] && LOCAL_DIRTY=1
            compute_today_total "$TRACKED_DAY"
        fi
    fi

    flush_standalone_if_dirty || true
    rm -f "$PID_FILE" "$RUNTIME_ENV" "$LAST_TOUCH_FILE" "$RUN_HIDDEN_FILE"
    log_msg "daemon stopped cleanly (mode=$SOURCE_MODE, hidden=$HUD_HIDDEN, today=${TODAY_HIGH_WATER_SEC}s, session=${SESSION_SEC}s)"
    exit 0
}

exec 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- 2>/dev/null
echo "$$" > "$PID_FILE"
trap cleanup_exit INT TERM HUP EXIT

init_hud_env
set_hud_hidden 0
find_touch_device || true
detect_touch_unpacker || true

set -- $(date '+%s %Y-%m-%d')
NOW="$1"
TRACKED_DAY="$2"

SOURCE_MODE=""
UPSTREAM_SIG=""
BASE_TODAY_SEC=0
LOCAL_DELTA_SEC=0
TODAY_HIGH_WATER_SEC=0
TODAY_TOTAL=0
LOCAL_DIRTY=0
PENDING_SAVE_DAY=""
PENDING_SAVE_SEC=0
LAST_FLUSH_TS="$NOW"
LAST_UPSTREAM_CHECK_TS=0

SESSION_SEC=0
SESSION_START_DAY="$TRACKED_DAY"
LEAVE_SINCE=0
IDLE_PAUSED=0
IN_PURE_VIEW=0
LAST_TICK_TS="$NOW"
LAST_TOUCH_RETRY_TS=0
ORIENT_REDRAW_AT=0
LAST_HUD_HIDDEN=0
LAST_ENV_KEY=""
LAST_RENDERED_KEY=""
LAST_RENDERED_EST_W=0
LAST_LOG_STATE=""

echo "$NOW" > "$LAST_TOUCH_FILE"
sync_today_source "$TRACKED_DAY" "$NOW"
compute_today_total "$TRACKED_DAY"
build_hud_strings "$TODAY_TOTAL" "$SESSION_SEC"
write_runtime_env
LAST_ENV_KEY="${HUD_TEXT}|${SCREEN_W}x${SCREEN_H}|${SCREEN_ORIENT:-U}|${BOT_Y}|${EFFECTIVE_SIDE_MARGIN}"

FONT_NAME="${HUD_FONT##*/}"
FW_VER="$(get_firmware_summary)"
EPDC_MODE="$(get_prop com.lab126.winmgr epdcMode)"
log_msg "=== Reading HUD v${HUD_VERSION} started (pid=$$, fw='${FW_VER}', lang=${ACTIVE_LANG}[${LANG_SOURCE}], tap_hide=${TAP_FOOTER_HIDE}[${TOUCH_UNPACKER:-none}], font=${FONT_NAME:-BUILTIN}, px=${ACTIVE_FONT_PX}, fbink=${FBINK}, screen=${SCREEN_W}x${SCREEN_H}, ori=${SCREEN_ORIENT:-U}, y=$BOT_Y, bh=${ACTIVE_BOT_H}, bm=${ACTIVE_BOT_BOTTOM_MARGIN}, pad=${HUD_PADDING:-VERTICAL}, margin=$EFFECTIVE_SIDE_MARGIN, wf=$WAVEFORM, epdc=${EPDC_MODE:-NA}, mode=$SOURCE_MODE, base=${BASE_TODAY_SEC}s, touch=${TOUCH_DEV:-NONE}, poll=${READ_POLL_SEC}s/${UPSTREAM_POLL_SEC}s) ==="
if [ -z "$TOUCH_DEV" ]; then
    log_msg "warn: touch device not detected; idle auto-pause disabled until touch node appears"
fi

while :; do
    set -- $(date '+%s %Y-%m-%d')
    NOW="$1"
    TODAY="$2"

    PWR="$(get_prop com.lab126.powerd state)"
    if [ "$PWR" != "active" ]; then
        stop_touch_watcher
        flush_standalone_if_dirty || true
        IN_PURE_VIEW=0
        ORIENT_REDRAW_AT=0
        LAST_RENDERED_KEY=""
        LAST_RENDERED_EST_W=0
        [ "$LEAVE_SINCE" -eq 0 ] && LEAVE_SINCE="$NOW"
        if [ "$LAST_LOG_STATE" != "sleep:$PWR" ]; then
            log_msg "suspend-wait (power=$PWR)"
            LAST_LOG_STATE="sleep:$PWR"
        fi
        if command -v lipc-wait-event >/dev/null 2>&1; then
            interruptible_lipc_wait
        else
            interruptible_sleep 15
        fi
        LAST_TICK_TS="$(date +%s)"
        continue
    fi

    # Hot-reload tap-to-hide flag from RAM (zero flash I/O, zero forks)
    read_hud_hidden
    if [ "$HUD_HIDDEN" != "$LAST_HUD_HIDDEN" ]; then
        LAST_HUD_HIDDEN="$HUD_HIDDEN"
    fi

    # Keep daily baseline aligned across midnight & upstream TSV flushes (USB-safe, throttled)
    sync_today_source "$TODAY" "$NOW"

    if is_reader_app_active; then
        # Reset session if user was away (sleep/library) longer than SESSION_RESET_SEC
        if [ "$LEAVE_SINCE" -gt 0 ]; then
            AWAY_SEC=$((NOW - LEAVE_SINCE))
            [ "$AWAY_SEC" -lt 0 ] && AWAY_SEC=0
            if [ "$SESSION_RESET_SEC" -gt 0 ] && [ "$AWAY_SEC" -ge "$SESSION_RESET_SEC" ]; then
                SESSION_SEC=0
                SESSION_START_DAY="$TODAY"
                log_msg "session reset after ${AWAY_SEC}s away"
            fi
            LEAVE_SINCE=0
            echo "$NOW" > "$LAST_TOUCH_FILE"
            IDLE_PAUSED=0
        fi

        # Check idle timeout only when a readable touch device is active
        CAN_DETECT_IDLE=0
        if [ -n "$TOUCH_DEV" ] && [ -r "$TOUCH_DEV" ]; then
            if [ "$IN_PURE_VIEW" -eq 0 ] || is_touch_watcher_alive; then
                CAN_DETECT_IDLE=1
            fi
        fi

        LAST_TOUCH="$NOW"
        if [ -r "$LAST_TOUCH_FILE" ]; then
            IFS= read -r LAST_TOUCH < "$LAST_TOUCH_FILE" 2>/dev/null || LAST_TOUCH="$NOW"
        fi
        case "$LAST_TOUCH" in ''|*[!0-9]*) LAST_TOUCH="$NOW" ;; esac
        IDLE_ELAPSED=$((NOW - LAST_TOUCH))
        [ "$IDLE_ELAPSED" -lt 0 ] && IDLE_ELAPSED=0

        DELTA=$((NOW - LAST_TICK_TS))
        [ "$DELTA" -lt 0 ] && DELTA=0
        [ "$DELTA" -gt 60 ] && DELTA=0
        LAST_TICK_TS="$NOW"

        if [ "$CAN_DETECT_IDLE" -eq 1 ] && [ "$IDLE_PAUSE_SEC" -gt 0 ] && [ "$IDLE_ELAPSED" -ge "$IDLE_PAUSE_SEC" ]; then
            if [ "$IDLE_PAUSED" -eq 0 ]; then
                IDLE_PAUSED=1
                flush_standalone_if_dirty || true
                log_msg "idle auto-paused after ${IDLE_ELAPSED}s without touch"
            fi
        else
            if [ "$IDLE_PAUSED" -eq 1 ]; then
                IDLE_PAUSED=0
                log_msg "resumed from idle pause"
            fi
            if [ "$DELTA" -gt 0 ]; then
                [ "$SESSION_SEC" -eq 0 ] && SESSION_START_DAY="$TODAY"
                LOCAL_DELTA_SEC=$((LOCAL_DELTA_SEC + DELTA))
                SESSION_SEC=$((SESSION_SEC + DELTA))
                [ "$SOURCE_MODE" = "standalone" ] && LOCAL_DIRTY=1
            fi
        fi

        compute_today_total "$TODAY"

        if is_pure_reading_view_fast; then
            # Detect orientation / screen dimension change (portrait <-> landscape).
            # When returning from menus (IN_PURE_VIEW==0), always verify root dimensions directly.
            GEOM_CHANGED=0
            if [ "$IN_PURE_VIEW" -eq 0 ]; then
                if sync_screen_geometry_if_changed 0 0; then
                    GEOM_CHANGED=1
                fi
            elif sync_screen_geometry_if_changed "$DETECTED_WIN_W" "$DETECTED_WIN_H"; then
                GEOM_CHANGED=1
            fi

            if [ "$GEOM_CHANGED" -eq 1 ]; then
                log_msg "screen geometry changed -> ${SCREEN_W}x${SCREEN_H} (y=$BOT_Y, margin=$EFFECTIVE_SIDE_MARGIN)"
                LAST_ENV_KEY=""
                LAST_RENDERED_KEY=""
                LAST_RENDERED_EST_W=0
                # Native landscape/portrait reflow takes ~0.8-1.5s and can erase an early paint;
                # schedule a guaranteed follow-up paint after reflow settles.
                ORIENT_REDRAW_AT=$((NOW + 1))
            fi

            build_hud_strings "$TODAY_TOTAL" "$SESSION_SEC"
            CUR_KEY="${HUD_HIDDEN}|${HUD_TEXT}"
            CUR_ENV_KEY="${HUD_TEXT}|${SCREEN_W}x${SCREEN_H}|${SCREEN_ORIENT:-U}|${BOT_Y}|${EFFECTIVE_SIDE_MARGIN}"

            # Keep /tmp/reading-hud/runtime.env up to date for touch_watcher
            if [ "$CUR_ENV_KEY" != "$LAST_ENV_KEY" ]; then
                write_runtime_env
                LAST_ENV_KEY="$CUR_ENV_KEY"
            fi

            if [ "$IN_PURE_VIEW" -eq 0 ]; then
                IN_PURE_VIEW=1
                LAST_LOG_STATE="reading"
                if ! start_touch_watcher; then
                    LAST_TOUCH_RETRY_TS="$NOW"
                fi
                if [ "$HUD_HIDDEN" -eq 0 ]; then
                    sleep_turn_delay
                    if is_pure_reading_view_fast; then
                        draw_footer_hud "$HUD_TEXT" "$HUD_TEXT_FALLBACK"
                        LAST_RENDERED_KEY="$CUR_KEY"
                        LAST_RENDERED_EST_W="$HUD_EST_W"
                    fi
                else
                    LAST_RENDERED_KEY="$CUR_KEY"
                    LAST_RENDERED_EST_W=0
                fi
            else
                # Auto-recover touch_watcher if it exited unexpectedly (throttled to every 10s)
                if ! is_touch_watcher_alive && [ $((NOW - LAST_TOUCH_RETRY_TS)) -ge 10 ]; then
                    LAST_TOUCH_RETRY_TS="$NOW"
                    if [ -z "$TOUCH_DEV" ] || [ ! -r "$TOUCH_DEV" ]; then
                        find_touch_device || true
                    fi
                    if [ -n "$TOUCH_DEV" ] && [ -r "$TOUCH_DEV" ] && start_touch_watcher; then
                        log_msg "touch watcher recovered (dev=$TOUCH_DEV)"
                    fi
                fi

                # Post-orientation-change follow-up paint once Kindle reflow completes
                if [ "$ORIENT_REDRAW_AT" -gt 0 ] && [ "$NOW" -ge "$ORIENT_REDRAW_AT" ]; then
                    ORIENT_REDRAW_AT=0
                    if [ "$HUD_HIDDEN" -eq 0 ]; then
                        draw_footer_hud "$HUD_TEXT" "$HUD_TEXT_FALLBACK"
                        LAST_RENDERED_KEY="$CUR_KEY"
                        LAST_RENDERED_EST_W="$HUD_EST_W"
                    fi
                elif [ "$CUR_KEY" != "$LAST_RENDERED_KEY" ]; then
                    if [ "$HUD_HIDDEN" -eq 1 ]; then
                        if [ "$LAST_RENDERED_EST_W" -gt 0 ]; then
                            clear_footer_hud_rect "$LAST_RENDERED_EST_W"
                        fi
                        LAST_RENDERED_KEY="$CUR_KEY"
                        LAST_RENDERED_EST_W=0
                    elif [ "$IDLE_PAUSED" -eq 0 ]; then
                        if [ "${HUD_PADDING:-VERTICAL}" != "BOTH" ] && [ "${HUD_PADDING:-VERTICAL}" != "FULL" ] \
                            && [ "$LAST_RENDERED_EST_W" -gt 0 ] && [ "$HUD_EST_W" -lt "$LAST_RENDERED_EST_W" ]; then
                            clear_footer_hud_rect "$LAST_RENDERED_EST_W"
                        fi
                        draw_footer_hud "$HUD_TEXT" "$HUD_TEXT_FALLBACK"
                        LAST_RENDERED_KEY="$CUR_KEY"
                        LAST_RENDERED_EST_W="$HUD_EST_W"
                    fi
                fi
            fi
        else
            build_hud_strings "$TODAY_TOTAL" "$SESSION_SEC"
            CUR_ENV_KEY="${HUD_TEXT}|${SCREEN_W}x${SCREEN_H}|${SCREEN_ORIENT:-U}|${BOT_Y}|${EFFECTIVE_SIDE_MARGIN}"
            if [ "$CUR_ENV_KEY" != "$LAST_ENV_KEY" ]; then
                write_runtime_env
                LAST_ENV_KEY="$CUR_ENV_KEY"
            fi

            if [ "$IN_PURE_VIEW" -eq 1 ]; then
                stop_touch_watcher
                IN_PURE_VIEW=0
                ORIENT_REDRAW_AT=0
                LAST_RENDERED_KEY=""
                LAST_RENDERED_EST_W=0
            fi
            if [ "$LAST_LOG_STATE" != "$READER_STATE_REASON" ]; then
                LAST_LOG_STATE="$READER_STATE_REASON"
            fi
        fi

        if { [ "$SOURCE_MODE" = "standalone" ] && [ "$LOCAL_DIRTY" -eq 1 ]; } || [ -n "$PENDING_SAVE_DAY" ]; then
            if [ $((NOW - LAST_FLUSH_TS)) -ge 60 ] || [ -n "$PENDING_SAVE_DAY" ]; then
                flush_standalone_if_dirty || true
            fi
        fi
        interruptible_sleep "$READ_POLL_SEC"
    else
        if [ "$IN_PURE_VIEW" -eq 1 ]; then
            stop_touch_watcher
            IN_PURE_VIEW=0
            ORIENT_REDRAW_AT=0
            LAST_RENDERED_KEY=""
            LAST_RENDERED_EST_W=0
        fi
        if [ "$LEAVE_SINCE" -eq 0 ]; then
            LEAVE_SINCE="$NOW"
            flush_standalone_if_dirty || true
        elif [ -n "$PENDING_SAVE_DAY" ]; then
            flush_standalone_if_dirty || true
        fi
        if [ "$LAST_LOG_STATE" != "$READER_STATE_REASON" ]; then
            LAST_LOG_STATE="$READER_STATE_REASON"
        fi
        LAST_TICK_TS="$NOW"
        interruptible_sleep 3
    fi
done
