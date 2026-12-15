#!/bin/sh
# Kindle Reading HUD v1.2.1 - Background Daemon
# Features:
#   - Read-only integration with /mnt/us/reading-time/reading-time.tsv (live delta + monotonic reconcile)
#   - Automatic standalone fallback (/mnt/us/reading-hud/daily.tsv) when upstream is absent
#   - USB-remount guard (never resets counters if /mnt/us is temporarily unmounted)
#   - Same-day monotonic guard (today never regresses or drops below same-day session)
#   - Independent session timer with configurable leave/sleep reset & idle auto-pause
#   - Direct touch-event redraw (~0.35-0.45s) + minute-change-only refresh
#   - Zero-CPU sleep via lipc-wait-event during screensaver/suspend

. /mnt/us/extensions/reading-hud/bin/hud-lib.sh

ensure_dirs
load_config
rotate_log_if_needed

stop_touch_watcher() {
    if [ -f "$TOUCH_PID_FILE" ]; then
        TPID="$(cat "$TOUCH_PID_FILE" 2>/dev/null)"
        [ -n "$TPID" ] && kill "$TPID" 2>/dev/null
        rm -f "$TOUCH_PID_FILE"
    fi
}

start_touch_watcher() {
    [ -n "$TOUCH_DEV" ] && [ -r "$TOUCH_DEV" ] || return 1
    if [ -f "$TOUCH_PID_FILE" ]; then
        TPID="$(cat "$TOUCH_PID_FILE" 2>/dev/null)"
        if [ -n "$TPID" ] && kill -0 "$TPID" 2>/dev/null; then
            return 0
        fi
    fi
    (
        exec 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- 2>/dev/null
        while dd if="$TOUCH_DEV" bs=4096 count=1 >/dev/null 2>&1; do
            date +%s > "$LAST_TOUCH_FILE" 2>/dev/null
            sleep_turn_delay
            if is_pure_reading_view_fast; then
                draw_from_runtime_env
            fi
            usleep 150000 2>/dev/null || true
        done
    ) </dev/null >/dev/null 2>&1 &
    echo "$!" > "$TOUCH_PID_FILE"
}

sync_today_source() {
    CUR_DAY="$1"

    # Guard: if /mnt/us is temporarily unmounted (USB storage mode or remount window),
    # never switch source mode or zero out counters.
    [ -d "$EXT_DIR" ] || return 0

    DAY_CHANGED=0
    if [ -n "$TRACKED_DAY" ] && [ "$CUR_DAY" != "$TRACKED_DAY" ]; then
        DAY_CHANGED=1
    fi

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
                write_local_today_sec "$TRACKED_DAY" $((BASE_TODAY_SEC + LOCAL_DELTA_SEC))
                LOCAL_DIRTY=0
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
    [ -d "$DATA_DIR" ] || return 0
    if [ "$SOURCE_MODE" = "standalone" ] && [ "$LOCAL_DIRTY" -eq 1 ] && [ -n "$TRACKED_DAY" ]; then
        TOTAL_SAVE=$((BASE_TODAY_SEC + LOCAL_DELTA_SEC))
        [ "$TOTAL_SAVE" -lt "$TODAY_HIGH_WATER_SEC" ] && TOTAL_SAVE="$TODAY_HIGH_WATER_SEC"
        write_local_today_sec "$TRACKED_DAY" "$TOTAL_SAVE"
        BASE_TODAY_SEC="$TOTAL_SAVE"
        LOCAL_DELTA_SEC=0
        LOCAL_DIRTY=0
        LAST_FLUSH_TS="$(date +%s)"
    fi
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
    stop_touch_watcher
    flush_standalone_if_dirty
    rm -f "$PID_FILE" "$RUNTIME_ENV" "$LAST_TOUCH_FILE"
    log_msg "daemon stopped cleanly (mode=$SOURCE_MODE, today=${TODAY_HIGH_WATER_SEC}s, session=${SESSION_SEC}s)"
    exit 0
}

exec 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- 2>/dev/null
echo "$$" > "$PID_FILE"
trap cleanup_exit INT TERM HUP EXIT

init_screen_metrics
resolve_cjk_font
find_touch_device

NOW="$(date +%s)"
TRACKED_DAY="$(date +%Y-%m-%d)"
SOURCE_MODE=""
UPSTREAM_SIG=""
BASE_TODAY_SEC=0
LOCAL_DELTA_SEC=0
TODAY_HIGH_WATER_SEC=0
TODAY_TOTAL=0
LOCAL_DIRTY=0
LAST_FLUSH_TS="$NOW"

SESSION_SEC=0
SESSION_START_DAY="$TRACKED_DAY"
LEAVE_SINCE=0
IDLE_PAUSED=0
IN_PURE_VIEW=0
LAST_TICK_TS="$NOW"
LAST_ENV_KEY=""
LAST_RENDERED_KEY=""
LAST_RENDERED_EST_W=0
LAST_LOG_STATE=""

echo "$NOW" > "$LAST_TOUCH_FILE"
sync_today_source "$TRACKED_DAY"
compute_today_total "$TRACKED_DAY"
build_hud_strings "$TODAY_TOTAL" "$SESSION_SEC"
write_runtime_env
LAST_ENV_KEY="$HUD_TEXT_ZH"

log_msg "=== Reading HUD v1.2.1 started (pid=$$, screen=${SCREEN_W}x${SCREEN_H}, y=$BOT_Y, px=$FONT_PX, pad=${HUD_PADDING:-VERTICAL}, margin=$EFFECTIVE_SIDE_MARGIN, wf=$WAVEFORM, mode=$SOURCE_MODE, base=${BASE_TODAY_SEC}s, touch=${TOUCH_DEV:-NONE}) ==="

while :; do
    NOW="$(date +%s)"
    TODAY="$(date +%Y-%m-%d)"

    PWR="$(get_prop com.lab126.powerd state)"
    if [ "$PWR" != "active" ]; then
        stop_touch_watcher
        flush_standalone_if_dirty
        IN_PURE_VIEW=0
        LAST_RENDERED_KEY=""
        LAST_RENDERED_EST_W=0
        [ "$LEAVE_SINCE" -eq 0 ] && LEAVE_SINCE="$NOW"
        if [ "$LAST_LOG_STATE" != "sleep:$PWR" ]; then
            log_msg "suspend-wait (power=$PWR)"
            LAST_LOG_STATE="sleep:$PWR"
        fi
        if command -v lipc-wait-event >/dev/null 2>&1; then
            lipc-wait-event -s 600 com.lab126.powerd outOfScreenSaver >/dev/null 2>&1 || true
        else
            sleep 15
        fi
        LAST_TICK_TS="$(date +%s)"
        continue
    fi

    # Keep daily baseline aligned across midnight & upstream TSV flushes (USB-safe)
    sync_today_source "$TODAY"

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

        # Check idle timeout based on last touch timestamp
        LAST_TOUCH="$NOW"
        [ -r "$LAST_TOUCH_FILE" ] && LAST_TOUCH="$(cat "$LAST_TOUCH_FILE" 2>/dev/null)"
        case "$LAST_TOUCH" in ''|*[!0-9]*) LAST_TOUCH="$NOW" ;; esac
        IDLE_ELAPSED=$((NOW - LAST_TOUCH))
        [ "$IDLE_ELAPSED" -lt 0 ] && IDLE_ELAPSED=0

        DELTA=$((NOW - LAST_TICK_TS))
        [ "$DELTA" -lt 0 ] && DELTA=0
        [ "$DELTA" -gt 60 ] && DELTA=0
        LAST_TICK_TS="$NOW"

        if [ "$IDLE_PAUSE_SEC" -gt 0 ] && [ "$IDLE_ELAPSED" -ge "$IDLE_PAUSE_SEC" ]; then
            if [ "$IDLE_PAUSED" -eq 0 ]; then
                IDLE_PAUSED=1
                flush_standalone_if_dirty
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
        build_hud_strings "$TODAY_TOTAL" "$SESSION_SEC"
        CUR_KEY="$HUD_TEXT_ZH"

        # Always keep /tmp/reading-hud/runtime.env up to date so touch_watcher never paints stale text
        if [ "$CUR_KEY" != "$LAST_ENV_KEY" ]; then
            write_runtime_env
            LAST_ENV_KEY="$CUR_KEY"
        fi

        if is_pure_reading_view_fast; then
            if [ "$IN_PURE_VIEW" -eq 0 ]; then
                IN_PURE_VIEW=1
                LAST_LOG_STATE="reading"
                start_touch_watcher
                sleep_turn_delay
                if is_pure_reading_view_fast; then
                    draw_footer_hud "$HUD_TEXT_ZH" "$HUD_TEXT_EN"
                    LAST_RENDERED_KEY="$CUR_KEY"
                    LAST_RENDERED_EST_W="$HUD_EST_W"
                fi
            elif [ "$CUR_KEY" != "$LAST_RENDERED_KEY" ]; then
                if [ "$IDLE_PAUSED" -eq 0 ]; then
                    if [ "${HUD_PADDING:-VERTICAL}" != "BOTH" ] && [ "${HUD_PADDING:-VERTICAL}" != "FULL" ] \
                        && [ "$LAST_RENDERED_EST_W" -gt 0 ] && [ "$HUD_EST_W" -lt "$LAST_RENDERED_EST_W" ]; then
                        clear_footer_hud_rect "$LAST_RENDERED_EST_W"
                    fi
                    draw_footer_hud "$HUD_TEXT_ZH" "$HUD_TEXT_EN"
                    LAST_RENDERED_KEY="$CUR_KEY"
                    LAST_RENDERED_EST_W="$HUD_EST_W"
                fi
            fi
        else
            if [ "$IN_PURE_VIEW" -eq 1 ]; then
                stop_touch_watcher
                IN_PURE_VIEW=0
                LAST_RENDERED_KEY=""
                LAST_RENDERED_EST_W=0
            fi
            if [ "$LAST_LOG_STATE" != "$READER_STATE_REASON" ]; then
                LAST_LOG_STATE="$READER_STATE_REASON"
            fi
        fi

        if [ "$SOURCE_MODE" = "standalone" ] && [ "$LOCAL_DIRTY" -eq 1 ] && [ $((NOW - LAST_FLUSH_TS)) -ge 60 ]; then
            flush_standalone_if_dirty
        fi
        sleep 1
    else
        if [ "$IN_PURE_VIEW" -eq 1 ]; then
            stop_touch_watcher
            IN_PURE_VIEW=0
            LAST_RENDERED_KEY=""
            LAST_RENDERED_EST_W=0
        fi
        if [ "$LEAVE_SINCE" -eq 0 ]; then
            LEAVE_SINCE="$NOW"
            flush_standalone_if_dirty
        fi
        if [ "$LAST_LOG_STATE" != "$READER_STATE_REASON" ]; then
            LAST_LOG_STATE="$READER_STATE_REASON"
        fi
        LAST_TICK_TS="$NOW"
        sleep 3
    fi
done
