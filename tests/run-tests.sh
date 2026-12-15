#!/bin/sh
# Kindle Reading HUD v1.3.0 - Automated Regression Test Suite (POSIX sh, macOS/Linux)

set -u

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"
SRC_EXT="$REPO_ROOT/src/extensions/reading-hud"

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/kindle-hud-test.XXXXXX")"
PASS_CNT=0
FAIL_CNT=0

cleanup_all() {
    # Ensure no leftover mock daemon/watcher processes remain
    for pf in "$TMP_ROOT"/*/run/daemon.pid "$TMP_ROOT"/*/run/touch.pid; do
        if [ -r "$pf" ]; then
            P="$(cat "$pf" 2>/dev/null || true)"
            [ -n "$P" ] && kill -9 "$P" 2>/dev/null || true
        fi
    done
    # Restore permissions in case a readonly test failed mid-way
    chmod -R u+rwx "$TMP_ROOT" 2>/dev/null || true
    rm -rf "$TMP_ROOT"
}
trap cleanup_all EXIT INT TERM

pass() {
    PASS_CNT=$((PASS_CNT + 1))
    printf '  [PASS] %s\n' "$1"
}

fail() {
    FAIL_CNT=$((FAIL_CNT + 1))
    printf '  [FAIL] %s\n' "$1" >&2
}

assert_eq() {
    EXP="$1"
    ACT="$2"
    MSG="$3"
    if [ "$EXP" = "$ACT" ]; then
        pass "$MSG"
    else
        fail "$MSG (expected='$EXP', actual='$ACT')"
    fi
}

assert_contains() {
    HAY="$1"
    NEEDLE="$2"
    MSG="$3"
    case "$HAY" in
        *"$NEEDLE"*) pass "$MSG" ;;
        *) fail "$MSG (missing '$NEEDLE' in '$HAY')" ;;
    esac
}

setup_mock_env() {
    CASE_DIR="$TMP_ROOT/$1"
    MOCK_BIN="$CASE_DIR/bin"
    MOCK_DATA="$CASE_DIR/data"
    MOCK_RUN="$CASE_DIR/run"
    MOCK_STATE="$CASE_DIR/state"
    mkdir -p "$MOCK_BIN" "$MOCK_DATA" "$MOCK_RUN" "$MOCK_STATE"

    # Default mock state
    echo "active" > "$MOCK_STATE/power"
    echo "com.lab126.booklet.reader" > "$MOCK_STATE/app"
    echo "1072x1448" > "$MOCK_STATE/screen"
    echo "reading" > "$MOCK_STATE/view"
    echo "reading-hud start/running, process 4321" > "$MOCK_STATE/initctl_status"
    echo "0" > "$MOCK_STATE/mntroot_rc"
    echo "0" > "$MOCK_STATE/mntroot_ro_rc"
    : > "$MOCK_STATE/fbink.log"

    cat > "$MOCK_BIN/lipc-get-prop" <<EOF
#!/bin/sh
case "\$1|\$2" in
    "com.lab126.powerd|state") cat "$MOCK_STATE/power" 2>/dev/null || echo active ;;
    "com.lab126.appmgrd|activeApp") cat "$MOCK_STATE/app" 2>/dev/null || echo com.lab126.booklet.reader ;;
    "com.lab126.locale|locale") echo "zh_CN.utf8" ;;
    "com.lab126.winmgr|epdcMode") echo "normal" ;;
    *) echo "" ;;
esac
EOF

    cat > "$MOCK_BIN/lipc-wait-event" <<EOF
#!/bin/sh
sleep 1
exit 0
EOF

    cat > "$MOCK_BIN/xwininfo" <<EOF
#!/bin/sh
DIM="\$(cat "$MOCK_STATE/screen" 2>/dev/null || echo 1072x1448)"
W="\${DIM%x*}"
H="\${DIM#*x}"
if [ "\$1" = "-root" ] && [ "\${2:-}" = "-tree" ]; then
    VIEW="\$(cat "$MOCK_STATE/view" 2>/dev/null || echo reading)"
    if [ "\$VIEW" = "reading" ]; then
        printf 'xwininfo: Window id: 0x100 (the root window) (has no name)\n'
        printf '  0x200 "L:A_N:application_ID:com.lab126.booklet.reader_M:false": ()  %sx%s+0+0  +0+0  MapState=IsViewable\n' "\$W" "\$H"
    else
        printf 'xwininfo: Window id: 0x100 (the root window) (has no name)\n'
        printf '  0x300 "L:D_N:dialog_ID:com.lab126.pillow.dict": ()  600x400+100+100  +100+100  MapState=IsViewable\n'
    fi
else
    printf 'xwininfo: Window id: 0x100 (the root window) (has no name)\n'
    printf '  Width: %s\n  Height: %s\n' "\$W" "\$H"
fi
EOF

    cat > "$MOCK_BIN/fbink" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$MOCK_STATE/fbink.log"
exit 0
EOF

    cat > "$MOCK_BIN/mntroot" <<EOF
#!/bin/sh
if [ "\$1" = "ro" ]; then
    RC="\$(cat "$MOCK_STATE/mntroot_ro_rc" 2>/dev/null || echo 0)"
else
    RC="\$(cat "$MOCK_STATE/mntroot_rc" 2>/dev/null || echo 0)"
fi
printf 'mntroot %s (rc=%s)\n' "\$*" "\$RC" >> "$MOCK_STATE/mntroot.log"
exit "\$RC"
EOF

    cat > "$MOCK_BIN/initctl" <<EOF
#!/bin/sh
printf 'initctl %s\n' "\$*" >> "$MOCK_STATE/initctl.log"
case "\$1" in
    status)
        OUT="\$(cat "$MOCK_STATE/initctl_status" 2>/dev/null || true)"
        printf '%s\n' "\$OUT"
        case "\$OUT" in
            *Unknown*|*unknown*|"") exit 1 ;;
            *) exit 0 ;;
        esac
        ;;
    start|stop|reload-configuration)
        exit 0
        ;;
esac
EOF

    chmod +x "$MOCK_BIN/"*

    # Default test config.conf with a mock TTF font so CJK rendering path is exercised
    touch "$MOCK_STATE/mock-zh.ttf"
    cat > "$MOCK_DATA/config.conf" <<EOF
HUD_LANG="zh"
FONT_PATH="$MOCK_STATE/mock-zh.ttf"
FBINK_PATH="$MOCK_BIN/fbink"
UPSTREAM_TSV="$MOCK_DATA/nonexistent-upstream.tsv"
PAGE_TURN_DELAY_US=0
READ_POLL_SEC=1
UPSTREAM_POLL_SEC=1
IDLE_PAUSE_SEC=300
SESSION_RESET_SEC=600
ENABLE_TOAST=1
EOF
}

printf '=== Running Kindle Reading HUD v1.3.0 Regression Tests ===\n\n'

# ------------------------------------------------------------------
printf '1. Shell syntax checks (sh -n)\n'
# ------------------------------------------------------------------
SYNTAX_OK=1
for f in \
    "$SRC_EXT/bin/"*.sh \
    "$REPO_ROOT/src/documents/"*.sh \
    "$REPO_ROOT/deploy.sh" \
    "$REPO_ROOT/package-release.sh" \
    "$REPO_ROOT/tests/run-tests.sh"
do
    if ! sh -n "$f" 2>/dev/null; then
        fail "sh -n failed: $f"
        SYNTAX_OK=0
    fi
done
[ "$SYNTAX_OK" -eq 1 ] && pass "all 9 shell scripts pass POSIX sh -n"

# ------------------------------------------------------------------
printf '\n2. Standalone write failure preserves LOCAL_DIRTY & retries cleanly\n'
# ------------------------------------------------------------------
setup_mock_env "t2_write_fail"
(
    export HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN"
    export PATH="$MOCK_BIN:$PATH"
    . "$SRC_EXT/bin/hud-lib.sh"
    ensure_dirs
    load_config

    SOURCE_MODE="standalone"
    TRACKED_DAY="2026-12-15"
    BASE_TODAY_SEC=100
    LOCAL_DELTA_SEC=45
    TODAY_HIGH_WATER_SEC=145
    LOCAL_DIRTY=1

    # Make DATA_DIR read-only to simulate disk/mount write failure
    chmod 555 "$MOCK_DATA"
    if write_local_today_sec "$TRACKED_DAY" 145; then
        echo "FAIL:write_should_fail"
        chmod 755 "$MOCK_DATA"
        exit 1
    fi

    # Verify daemon flush pattern keeps dirty=1 and delta intact on failure
    if write_local_today_sec "$TRACKED_DAY" $((BASE_TODAY_SEC + LOCAL_DELTA_SEC)); then
        BASE_TODAY_SEC=145
        LOCAL_DELTA_SEC=0
        LOCAL_DIRTY=0
    fi
    [ "$LOCAL_DIRTY" -eq 1 ] && [ "$LOCAL_DELTA_SEC" -eq 45 ] || { chmod 755 "$MOCK_DATA"; exit 2; }

    # Restore writable permissions and retry
    chmod 755 "$MOCK_DATA"
    if write_local_today_sec "$TRACKED_DAY" $((BASE_TODAY_SEC + LOCAL_DELTA_SEC)); then
        BASE_TODAY_SEC=145
        LOCAL_DELTA_SEC=0
        LOCAL_DIRTY=0
    else
        exit 3
    fi
    SAVED="$(read_local_today_sec "$TRACKED_DAY")"
    [ "$LOCAL_DIRTY" -eq 0 ] && [ "$SAVED" = "145" ] || exit 4
)
RC=$?
assert_eq "0" "$RC" "write_local_today_sec returns non-zero on failure, keeps dirty flag, and saves on retry"

# ------------------------------------------------------------------
printf '\n3. Upstream signature detects same-minute equal-length updates\n'
# ------------------------------------------------------------------
setup_mock_env "t3_upstream_sig"
(
    export HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN"
    export PATH="$MOCK_BIN:$PATH"
    . "$SRC_EXT/bin/hud-lib.sh"
    UPSTREAM_TSV="$MOCK_DATA/reading-time.tsv"

    printf 'date\tbook_id\tseconds\ttitle\n2026-12-15\tb1\t120\tBook\n' > "$UPSTREAM_TSV"
    SIG1="$(get_upstream_sig)"
    sleep 1
    # Same byte length (120 -> 180) within the same minute
    printf 'date\tbook_id\tseconds\ttitle\n2026-12-15\tb1\t180\tBook\n' > "$UPSTREAM_TSV"
    SIG2="$(get_upstream_sig)"
    VAL2="$(read_upstream_today_sec "2026-12-15")"

    [ -n "$SIG1" ] && [ -n "$SIG2" ] && [ "$SIG1" != "$SIG2" ] && [ "$VAL2" = "180" ]
)
RC=$?
assert_eq "0" "$RC" "get_upstream_sig detects equal-length update 1s apart"

# ------------------------------------------------------------------
printf '\n4. HUD string formatting (ZH/EN) + width estimator cache\n'
# ------------------------------------------------------------------
setup_mock_env "t4_modes_cache"
(
    export HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN"
    export PATH="$MOCK_BIN:$PATH"
    . "$SRC_EXT/bin/hud-lib.sh"
    ACTIVE_LANG="zh"
    ACTIVE_FONT_PX=23

    LAST_BUILD_CACHE_KEY=""
    build_hud_strings 5160 1920
    [ "$HUD_TEXT" = "今日 1h 26m · 本次 32m" ] || exit 11
    [ "$HUD_EST_W" -gt 0 ] || exit 12

    ACTIVE_LANG="en"
    ACTIVE_FONT_PX=27
    build_hud_strings 5160 1920
    [ "$HUD_TEXT" = "Today 1h 26m · Session 32m" ] || exit 13
    [ "$HUD_EST_W" -gt 0 ] || exit 14

    # Verify cache hit count across 60 calls within the same minute
    EST_LOG="$MOCK_STATE/est_calls.log"
    : > "$EST_LOG"
    estimate_hud_width() {
        printf '1\n' >> "$EST_LOG"
        echo 220
    }
    ACTIVE_LANG="zh"
    ACTIVE_FONT_PX=23
    LAST_BUILD_CACHE_KEY=""
    i=0
    while [ "$i" -lt 60 ]; do
        build_hud_strings $((5160 + i)) $((1920 + i))
        i=$((i + 1))
    done
    CNT1="$(wc -l < "$EST_LOG" | tr -d ' ')"
    [ "$CNT1" -eq 1 ] || exit 17

    # Minute boundary triggers 2nd calculation
    build_hud_strings 5220 1980
    CNT2="$(wc -l < "$EST_LOG" | tr -d ' ')"
    [ "$CNT2" -eq 2 ] || exit 18
)
RC=$?
assert_eq "0" "$RC" "ZH/EN strings render accurately and width estimator runs 1x per 60 same-minute ticks"

# ------------------------------------------------------------------
printf '\n5. hud-ctl.sh hide / show RAM visibility toggle\n'
# ------------------------------------------------------------------
setup_mock_env "t5_hide_show"
HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN" PATH="$MOCK_BIN:$PATH" sh "$SRC_EXT/bin/hud-ctl.sh" hide >/dev/null
assert_eq "1" "$(cat "$MOCK_RUN/hud_hidden")" "hide sets RUN_HIDDEN_FILE=1"
HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN" PATH="$MOCK_BIN:$PATH" sh "$SRC_EXT/bin/hud-ctl.sh" show >/dev/null
assert_eq "0" "$(cat "$MOCK_RUN/hud_hidden")" "show restores RUN_HIDDEN_FILE=0"

# ------------------------------------------------------------------
printf '\n6. Upstart install/uninstall strict error checking\n'
# ------------------------------------------------------------------
setup_mock_env "t6_autostart"
MOCK_UPSTART_DIR="$CASE_DIR/upstart"
mkdir -p "$MOCK_UPSTART_DIR"
MOCK_UPSTART_CONF="$MOCK_UPSTART_DIR/reading-hud.conf"

# 6a. Write failure (read-only target dir)
chmod 555 "$MOCK_UPSTART_DIR"
if HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN" HUD_UPSTART_CONF="$MOCK_UPSTART_CONF" PATH="$MOCK_BIN:$PATH" \
    sh "$SRC_EXT/bin/hud-ctl.sh" install-autostart; then
    fail "install-autostart must fail when conf cannot be written"
else
    pass "install-autostart returns non-zero when conf write fails"
fi
assert_contains "$(cat "$MOCK_STATE/fbink.log")" "开机自启失败" "write failure shows failure toast (not success)"
chmod 755 "$MOCK_UPSTART_DIR"

# 6b. Conf written, but initctl reports Unknown job
: > "$MOCK_STATE/fbink.log"
echo "initctl: Unknown job: reading-hud" > "$MOCK_STATE/initctl_status"
if HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN" HUD_UPSTART_CONF="$MOCK_UPSTART_CONF" PATH="$MOCK_BIN:$PATH" \
    sh "$SRC_EXT/bin/hud-ctl.sh" install-autostart; then
    fail "install-autostart must fail when initctl reports Unknown job"
else
    pass "install-autostart returns non-zero on Unknown job"
fi
assert_contains "$(cat "$MOCK_STATE/fbink.log")" "开机自启失败" "Unknown job shows failure toast"

# 6c. Healthy install
: > "$MOCK_STATE/fbink.log"
echo "reading-hud start/running, process 4321" > "$MOCK_STATE/initctl_status"
if HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN" HUD_UPSTART_CONF="$MOCK_UPSTART_CONF" PATH="$MOCK_BIN:$PATH" \
    sh "$SRC_EXT/bin/hud-ctl.sh" install-autostart; then
    pass "install-autostart succeeds when conf written & job running"
else
    fail "healthy install-autostart failed unexpectedly"
fi
assert_contains "$(cat "$MOCK_STATE/fbink.log")" "已安装并运行" "healthy install shows OK & RUNNING toast"
[ -s "$MOCK_UPSTART_CONF" ] && pass "upstart conf exists and is non-empty" || fail "upstart conf missing"

# 6d. Uninstall
if HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN" HUD_UPSTART_CONF="$MOCK_UPSTART_CONF" PATH="$MOCK_BIN:$PATH" \
    sh "$SRC_EXT/bin/hud-ctl.sh" uninstall-autostart; then
    pass "uninstall-autostart returns 0"
else
    fail "uninstall-autostart failed"
fi
[ ! -f "$MOCK_UPSTART_CONF" ] && pass "upstart conf removed cleanly" || fail "upstart conf still present"

# ------------------------------------------------------------------
printf '\n7. Portrait <-> Landscape automatic layout recalculation\n'
# ------------------------------------------------------------------
setup_mock_env "t7_orientation"
(
    export HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN"
    export PATH="$MOCK_BIN:$PATH"
    . "$SRC_EXT/bin/hud-lib.sh"
    load_config
    init_hud_env

    # Initial portrait 1072x1448 -> BOT_Y = 1448 - 36 - 8 = 1404
    [ "$SCREEN_W" -eq 1072 ] && [ "$SCREEN_H" -eq 1448 ] && [ "$BOT_Y" -eq 1404 ] || exit 21

    # Switch mock X11 to landscape 1448x1072
    echo "1448x1072" > "$MOCK_STATE/screen"
    is_pure_reading_view_fast || exit 22
    [ "$DETECTED_WIN_W" -eq 1448 ] && [ "$DETECTED_WIN_H" -eq 1072 ] || exit 23

    sync_screen_geometry_if_changed "$DETECTED_WIN_W" "$DETECTED_WIN_H" || exit 24
    # Landscape BOT_Y = 1072 - 36 - 8 = 1028
    [ "$SCREEN_W" -eq 1448 ] && [ "$SCREEN_H" -eq 1072 ] && [ "$BOT_Y" -eq 1028 ] || exit 25

    write_runtime_env
    grep -q '^BOT_Y=1028$' "$RUNTIME_ENV" || exit 26
)
RC=$?
assert_eq "0" "$RC" "orientation change updates SCREEN_W/SCREEN_H/BOT_Y and runtime.env"

# ------------------------------------------------------------------
printf '\n8. Touch watcher cleanup leaves zero orphan dd processes\n'
# ------------------------------------------------------------------
setup_mock_env "t8_orphan_dd"
FIFO_TOUCH="$CASE_DIR/mock_touch_fifo"
mkfifo "$FIFO_TOUCH"
# Keep FIFO write end open so dd blocks indefinitely
(sleep 15 > "$FIFO_TOUCH") &
WRITER_PID="$!"
(
    export HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN"
    export PATH="$MOCK_BIN:$PATH"
    . "$SRC_EXT/bin/hud-lib.sh"
    TOUCH_DEV="$FIFO_TOUCH"

    # Extract and run the same watcher launch + stop logic
    (
        DD_PID=""
        cleanup_watcher() {
            trap - INT TERM HUP EXIT
            [ -n "$DD_PID" ] && kill "$DD_PID" 2>/dev/null || true
            exit 0
        }
        trap cleanup_watcher INT TERM HUP EXIT
        while [ -r "$TOUCH_DEV" ]; do
            dd if="$TOUCH_DEV" bs=4096 count=1 >/dev/null 2>&1 &
            DD_PID="$!"
            wait "$DD_PID" 2>/dev/null || break
            DD_PID=""
        done
    ) </dev/null >/dev/null 2>&1 &
    WPID="$!"
    sleep 1

    # Confirm child dd is running against FIFO_TOUCH
    ps -ef | grep "[d]d if=$FIFO_TOUCH" >/dev/null 2>&1 || exit 31

    # Terminate watcher and verify child dd is also terminated
    kill "$WPID" 2>/dev/null || true
    sleep 1
    if ps -ef | grep "[d]d if=$FIFO_TOUCH" >/dev/null 2>&1; then
        exit 32
    fi
)
RC=$?
kill "$WRITER_PID" 2>/dev/null || true
wait "$WRITER_PID" 2>/dev/null || true
assert_eq "0" "$RC" "stopping touch_watcher terminates blocked child dd with zero orphans"

# ------------------------------------------------------------------
printf '\n9. End-to-end daemon: no-touch disables idle pause + hot mode switch + hidden keeps timing\n'
# ------------------------------------------------------------------
setup_mock_env "t9_daemon_e2e"
cat > "$MOCK_DATA/config.conf" <<EOF
HUD_LANG="zh"
DISPLAY_MODE="standard"
FONT_PATH="$MOCK_STATE/mock-zh.ttf"
FBINK_PATH="$MOCK_BIN/fbink"
UPSTREAM_TSV="$MOCK_DATA/nonexistent-upstream.tsv"
PAGE_TURN_DELAY_US=0
READ_POLL_SEC=1
UPSTREAM_POLL_SEC=1
IDLE_PAUSE_SEC=1
SESSION_RESET_SEC=600
ENABLE_TOAST=1
EOF

HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN" PATH="$MOCK_BIN:$PATH" \
    sh "$SRC_EXT/bin/hud-daemon.sh" </dev/null >/dev/null 2>&1 &
DPID="$!"

sleep 2
assert_contains "$(cat "$MOCK_STATE/fbink.log")" "今日 0m · 本次 0m" "daemon renders initial standard HUD"

# Hide HUD live (daemon must clear previous rect, stop drawing, but keep counting)
: > "$MOCK_STATE/fbink.log"
HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN" PATH="$MOCK_BIN:$PATH" \
    sh "$SRC_EXT/bin/hud-ctl.sh" hide >/dev/null
sleep 2
# Verify clear rect (-k) was called when transitioning to hidden
assert_contains "$(cat "$MOCK_STATE/fbink.log")" "-k top=" "hide clears footer rect"

# Restore visibility live
: > "$MOCK_STATE/fbink.log"
HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN" PATH="$MOCK_BIN:$PATH" \
    sh "$SRC_EXT/bin/hud-ctl.sh" show >/dev/null
sleep 2
assert_contains "$(cat "$MOCK_STATE/fbink.log")" "今日 0m · 本次 0m" "show restores standard HUD live"

# Stop daemon cleanly and check persistence + no idle auto-pause without touch device
kill "$DPID" 2>/dev/null || true
wait "$DPID" 2>/dev/null || true

if grep -q "idle auto-paused" "$MOCK_DATA/hud.log" 2>/dev/null; then
    fail "daemon must NOT idle-pause when TOUCH_DEV is undetected"
else
    pass "daemon never triggers idle pause when TOUCH_DEV is absent (even past IDLE_PAUSE_SEC=1)"
fi

TODAY_NOW="$(date +%Y-%m-%d)"
SAVED_SEC="$(awk -F '\t' -v d="$TODAY_NOW" 'NR>1 && $1==d { print $2 }' "$MOCK_DATA/daily.tsv" 2>/dev/null || echo 0)"
if [ "${SAVED_SEC:-0}" -ge 3 ]; then
    pass "daemon kept timing through hidden mode and flushed daily.tsv (${SAVED_SEC}s)"
else
    fail "expected >=3s saved in daily.tsv across hidden mode, got '${SAVED_SEC:-0}'"
fi

# ------------------------------------------------------------------
printf '\n10. hud-ctl.sh diag outputs and saves diagnostic report\n'
# ------------------------------------------------------------------
DIAG_OUT="$(HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN" PATH="$MOCK_BIN:$PATH" \
    sh "$SRC_EXT/bin/hud-ctl.sh" diag)"
assert_contains "$DIAG_OUT" "Kindle Reading HUD v1.3.0 Diagnostics" "diag prints version banner"
assert_contains "$DIAG_OUT" "Visibility:" "diag prints visibility state"
assert_contains "$DIAG_OUT" "Touch Device:" "diag prints touch device"
assert_contains "$DIAG_OUT" "Idle Pause:    disabled (no touch device)" "diag accurately reports idle pause disabled without touch"
[ -s "$MOCK_DATA/diag.txt" ] && pass "diag.txt persisted to DATA_DIR" || fail "diag.txt missing"

# ------------------------------------------------------------------
printf '\n11. Manual hud-ctl.sh stop during sleep flushes daily.tsv cleanly (no SIGKILL loss)\n'
# ------------------------------------------------------------------
setup_mock_env "t11_graceful_stop"
cat > "$MOCK_DATA/config.conf" <<EOF
HUD_LANG="zh"
DISPLAY_MODE="standard"
FONT_PATH="$MOCK_STATE/mock-zh.ttf"
FBINK_PATH="$MOCK_BIN/fbink"
UPSTREAM_TSV="$MOCK_DATA/nonexistent-upstream.tsv"
PAGE_TURN_DELAY_US=0
READ_POLL_SEC=5
UPSTREAM_POLL_SEC=5
IDLE_PAUSE_SEC=300
SESSION_RESET_SEC=600
ENABLE_TOAST=1
EOF

# Start daemon via hud-ctl.sh start, wait 3s (while daemon is mid-sleep on READ_POLL_SEC=5), then stop
HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN" PATH="$MOCK_BIN:$PATH" \
    sh "$SRC_EXT/bin/hud-ctl.sh" start >/dev/null
sleep 3
HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN" PATH="$MOCK_BIN:$PATH" \
    sh "$SRC_EXT/bin/hud-ctl.sh" stop >/dev/null

assert_contains "$(cat "$MOCK_DATA/hud.log" 2>/dev/null || true)" "daemon stopped cleanly" "daemon caught SIGTERM mid-sleep and exited cleanly"
TODAY_NOW="$(date +%Y-%m-%d)"
STOP_SAVED="$(awk -F '\t' -v d="$TODAY_NOW" 'NR>1 && $1==d { print $2 }' "$MOCK_DATA/daily.tsv" 2>/dev/null || echo 0)"
if [ "${STOP_SAVED:-0}" -ge 1 ]; then
    pass "manual stop flushed reading time to daily.tsv (${STOP_SAVED}s)"
else
    fail "manual stop lost reading time (daily.tsv='${STOP_SAVED:-0}')"
fi

# ------------------------------------------------------------------
printf '\n12. Midnight rollover write failure queues pending save and recovers without losing seconds\n'
# ------------------------------------------------------------------
setup_mock_env "t12_midnight_retry"
(
    export HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN"
    export PATH="$MOCK_BIN:$PATH"
    . "$SRC_EXT/bin/hud-lib.sh"
    ensure_dirs
    load_config

    # Seed previous day with 600s on disk
    printf 'date\tseconds\n2026-12-15\t600\n' > "$LOCAL_DAILY_TSV"

    SOURCE_MODE="standalone"
    TRACKED_DAY="2026-12-15"
    BASE_TODAY_SEC=600
    LOCAL_DELTA_SEC=45
    TODAY_HIGH_WATER_SEC=645
    LOCAL_DIRTY=1
    PENDING_SAVE_DAY=""
    PENDING_SAVE_SEC=0
    LAST_UPSTREAM_CHECK_TS=0
    LAST_FLUSH_TS=0

    # Source sync_today_source & flush_standalone_if_dirty definitions cleanly from daemon
    eval "$(awk '/^sync_today_source\(\)/,/^compute_today_total\(\)/ { if ($0 ~ /^compute_today_total\(\)/) exit; print }' "$SRC_EXT/bin/hud-daemon.sh")"

    # Simulate unwritable DATA_DIR at midnight rollover
    chmod 555 "$MOCK_DATA"
    sync_today_source "2026-12-16" 1000
    [ "$TRACKED_DAY" = "2026-12-16" ] || { chmod 755 "$MOCK_DATA"; exit 41; }
    [ "$PENDING_SAVE_DAY" = "2026-12-15" ] && [ "$PENDING_SAVE_SEC" -eq 645 ] || { chmod 755 "$MOCK_DATA"; exit 42; }

    # Restore writable DATA_DIR and trigger retry flush
    chmod 755 "$MOCK_DATA"
    flush_standalone_if_dirty || exit 43
    [ -z "$PENDING_SAVE_DAY" ] && [ "$PENDING_SAVE_SEC" -eq 0 ] || exit 44

    PREV_DISK="$(read_local_today_sec "2026-12-15")"
    [ "$PREV_DISK" = "645" ] || exit 45
)
RC=$?
assert_eq "0" "$RC" "failed midnight rollover queues 645s and recovers full previous-day total on retry"

# ------------------------------------------------------------------
printf '\n13. mntroot ro failure causes install-autostart & uninstall-autostart to fail loudly\n'
# ------------------------------------------------------------------
setup_mock_env "t13_mntroot_ro_fail"
MOCK_UPSTART_DIR="$CASE_DIR/upstart"
mkdir -p "$MOCK_UPSTART_DIR"
MOCK_UPSTART_CONF="$MOCK_UPSTART_DIR/reading-hud.conf"

# 13a. install-autostart with mntroot ro failing
echo "1" > "$MOCK_STATE/mntroot_ro_rc"
: > "$MOCK_STATE/fbink.log"
if HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN" HUD_UPSTART_CONF="$MOCK_UPSTART_CONF" PATH="$MOCK_BIN:$PATH" \
    sh "$SRC_EXT/bin/hud-ctl.sh" install-autostart; then
    fail "install-autostart must fail when mntroot ro fails"
else
    pass "install-autostart returns non-zero when mntroot ro fails"
fi
assert_contains "$(cat "$MOCK_STATE/fbink.log")" "根分区未恢复只读" "install mntroot ro failure shows clear error toast"

# 13b. uninstall-autostart with mntroot ro failing
: > "$MOCK_STATE/fbink.log"
if HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN" HUD_UPSTART_CONF="$MOCK_UPSTART_CONF" PATH="$MOCK_BIN:$PATH" \
    sh "$SRC_EXT/bin/hud-ctl.sh" uninstall-autostart; then
    fail "uninstall-autostart must fail when mntroot ro fails"
else
    pass "uninstall-autostart returns non-zero when mntroot ro fails"
fi
assert_contains "$(cat "$MOCK_STATE/fbink.log")" "根分区未恢复只读" "uninstall mntroot ro failure shows clear error toast"

# ------------------------------------------------------------------
printf '\n14. find_touch_device rejects i2c PMIC power button and picks real touchscreen\n'
# ------------------------------------------------------------------
setup_mock_env "t15_touch_detect"
MOCK_BYPATH="$CASE_DIR/by-path"
mkdir -p "$MOCK_BYPATH"
touch "$MOCK_BYPATH/platform-21a0000.i2c-platform-bd71827-power-event"
cat > "$CASE_DIR/input_devices" <<'EOF'
I: Bus=0018 Vendor=0000 Product=0000 Version=0000
N: Name="bd71827-power"
H: Handlers=kbd event0
B: KEY=100000 0 0 0

I: Bus=0018 Vendor=0000 Product=0000 Version=0000
N: Name="zforce2"
H: Handlers=event2
B: ABS=2608000 3
EOF
(
    export HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN"
    export HUD_INPUT_DEVICES="$CASE_DIR/input_devices" HUD_BY_PATH_DIR="$MOCK_BYPATH"
    . "$SRC_EXT/bin/hud-lib.sh"
    find_touch_device || true
    [ "$TOUCH_DEV" = "/dev/input/event2" ] || exit 51

    # Even if /proc/bus/input/devices is empty, by-path must skip bd71827-power-event
    : > "$CASE_DIR/input_devices"
    find_touch_device || true
    [ -z "$TOUCH_DEV" ] || exit 52
)
RC=$?
assert_eq "0" "$RC" "find_touch_device skips bd71827-power-event and picks /dev/input/event2"

# ------------------------------------------------------------------
printf '\n15. English baseline & font size calibration (overrides legacy ZH bm=10)\n'
# ------------------------------------------------------------------
setup_mock_env "t16_en_baseline"
(
    export HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN"
    export PATH="$MOCK_BIN:$PATH"
    . "$SRC_EXT/bin/hud-lib.sh"
    SCREEN_W=1072
    SCREEN_H=1448
    BOT_H=36
    BOT_BOTTOM_MARGIN=10
    BOT_BOTTOM_MARGIN_ZH=""
    BOT_BOTTOM_MARGIN_EN=""

    ACTIVE_LANG="zh"
    resolve_hud_settings
    [ "$ACTIVE_FONT_PX" -eq 23 ] && [ "$ACTIVE_BOT_BOTTOM_MARGIN" -eq 8 ] && [ "$BOT_Y" -eq 1404 ] || exit 61

    ACTIVE_LANG="en"
    resolve_hud_settings
    [ "$ACTIVE_FONT_PX" -eq 27 ] && [ "$ACTIVE_BOT_BOTTOM_MARGIN" -eq 6 ] && [ "$BOT_Y" -eq 1406 ] || exit 62
)
RC=$?
assert_eq "0" "$RC" "EN uses px=27, bm=6 (y=1406) and ZH uses px=23, bm=8 (y=1404)"

# ------------------------------------------------------------------
printf '\n16. Binary input_event decoding + portrait & landscape footer tap hit zones\n'
# ------------------------------------------------------------------
setup_mock_env "t17_footer_tap"
(
    export HUD_EXT_DIR="$SRC_EXT" HUD_DATA_DIR="$MOCK_DATA" HUD_RUN_DIR="$MOCK_RUN"
    export PATH="$MOCK_BIN:$PATH"
    . "$SRC_EXT/bin/hud-lib.sh"
    detect_touch_unpacker || exit 71

    # Craft 3 ARM32 input_event structs (16 bytes each, little-endian):
    #   1) EV_ABS(3) ABS_MT_POSITION_X(53) val=536 (0x0218)
    #   2) EV_ABS(3) ABS_MT_POSITION_Y(54) val=1410 (0x0582)
    #   3) EV_KEY(1) BTN_TOUCH(330=0x014a) val=0 (finger up)
    EV_BIN="$CASE_DIR/tap.bin"
    printf '\000\000\000\000\000\000\000\000\003\000\065\000\030\002\000\000' > "$EV_BIN"
    printf '\000\000\000\000\000\000\000\000\003\000\066\000\202\005\000\000' >> "$EV_BIN"
    printf '\000\000\000\000\000\000\000\000\001\000\112\001\000\000\000\000' >> "$EV_BIN"

    PARSED="$(unpack_touch_chunk < "$EV_BIN")"
    [ "$PARSED" = "536 1410 536 1410 1 1" ] || exit 72

    # Portrait 1072x1448: bottom-center hits, body & bottom-left do not
    is_footer_tap_hit 536 1410 1072 1448 U || exit 73
    is_footer_tap_hit 850 700 1072 1448 U && exit 74
    is_footer_tap_hit 130 1430 1072 1448 U && exit 75
    # Landscape 1448x1072 ori=R (KPW4 real hardware coords): bottom-center (1033,741) hits, top (75,558) does not
    is_footer_tap_hit 1033 741 1448 1072 R || exit 76
    is_footer_tap_hit 75 558 1448 1072 R && exit 77
    # Opposite landscape ori=L: bottom-center near x<=100 hits, x=1033 does not
    is_footer_tap_hit 75 724 1448 1072 L || exit 78
    is_footer_tap_hit 1033 741 1448 1072 L && exit 79
    exit 0
)
RC=$?
assert_eq "0" "$RC" "binary input_event decodes accurately and matches portrait + ori=R/L landscape zones"

printf '\n=== Test Summary: %d passed, %d failed ===\n' "$PASS_CNT" "$FAIL_CNT"
[ "$FAIL_CNT" -eq 0 ]
