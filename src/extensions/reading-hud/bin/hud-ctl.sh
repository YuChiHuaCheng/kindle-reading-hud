#!/bin/sh
# Kindle Reading HUD v1.3.0 - Controller (start / stop / toggle / status / hide / show / diag / install-autostart / uninstall-autostart)

. "${HUD_EXT_DIR:-/mnt/us/extensions/reading-hud}/bin/hud-lib.sh"

UPSTART_NAME="reading-hud"
UPSTART_CONF="${HUD_UPSTART_CONF:-/etc/upstart/${UPSTART_NAME}.conf}"
AUTOSTART_LOG="$DATA_DIR/autostart.log"

ensure_dirs
load_config
init_hud_env

has_upstart_job() {
    [ -f "$UPSTART_CONF" ] && command -v initctl >/dev/null 2>&1
}

is_running() {
    if [ -r "$PID_FILE" ]; then
        PID=""
        IFS= read -r PID < "$PID_FILE" 2>/dev/null || true
        if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
            return 0
        fi
    fi
    return 1
}

is_touch_watcher_running() {
    if [ -r "$TOUCH_PID_FILE" ]; then
        TPID=""
        IFS= read -r TPID < "$TOUCH_PID_FILE" 2>/dev/null || true
        if [ -n "$TPID" ] && kill -0 "$TPID" 2>/dev/null; then
            return 0
        fi
    fi
    return 1
}

kill_manual_procs() {
    # Stop daemon FIRST so its SIGTERM trap can cleanly stop touch_watcher and flush daily.tsv
    if [ -r "$PID_FILE" ]; then
        PID=""
        IFS= read -r PID < "$PID_FILE" 2>/dev/null || true
        if [ -n "$PID" ]; then
            kill "$PID" 2>/dev/null || true
            # Wait up to ~3s for graceful flush & exit before falling back to SIGKILL
            if command -v usleep >/dev/null 2>&1; then
                d_i=0
                while [ "$d_i" -lt 30 ] && kill -0 "$PID" 2>/dev/null; do
                    usleep 100000 2>/dev/null || sleep 1
                    d_i=$((d_i + 1))
                done
            else
                d_i=0
                while [ "$d_i" -lt 3 ] && kill -0 "$PID" 2>/dev/null; do
                    sleep 1
                    d_i=$((d_i + 1))
                done
            fi
            kill -0 "$PID" 2>/dev/null && kill -9 "$PID" 2>/dev/null || true
        fi
        rm -f "$PID_FILE"
    fi
    # Sweep touch_watcher if it survived daemon exit
    if [ -r "$TOUCH_PID_FILE" ]; then
        TPID=""
        IFS= read -r TPID < "$TOUCH_PID_FILE" 2>/dev/null || true
        if [ -n "$TPID" ]; then
            kill "$TPID" 2>/dev/null || true
            w_i=0
            while [ "$w_i" -lt 4 ] && kill -0 "$TPID" 2>/dev/null; do
                usleep 50000 2>/dev/null || sleep 1
                w_i=$((w_i + 1))
            done
            kill -0 "$TPID" 2>/dev/null && kill -9 "$TPID" 2>/dev/null || true
        fi
        rm -f "$TOUCH_PID_FILE"
    fi
    # Sweep any lingering legacy PoC or stray hud-daemon processes in RAM (skip in sandboxed test mode)
    if [ -z "$HUD_EXT_DIR" ] && [ -d /proc ]; then
        SELF_PID="$$"
        for pdir in /proc/[0-9]*; do
            [ -r "$pdir/cmdline" ] || continue
            P="${pdir##*/}"
            [ "$P" = "$SELF_PID" ] && continue
            CMD="$(tr '\000' ' ' < "$pdir/cmdline" 2>/dev/null || true)"
            case "$CMD" in
                *reading-hud-poc*|*hud_poc.sh*|*hud-daemon.sh*)
                    kill "$P" 2>/dev/null || true
                    ;;
            esac
        done
    fi
    rm -f "$RUNTIME_ENV" "$LAST_TOUCH_FILE" "$RUN_HIDDEN_FILE" "$RUN_DIR/touch.chunk"
}

do_stop() {
    if has_upstart_job; then
        initctl stop "$UPSTART_NAME" >/dev/null 2>&1 || true
        usleep 250000 2>/dev/null || true
    fi
    kill_manual_procs
}

do_start() {
    do_stop
    if has_upstart_job; then
        if initctl start "$UPSTART_NAME" >/dev/null 2>&1; then
            log_msg "started via upstart ($UPSTART_NAME)"
            show_toast "阅读时长浮层：已开启（开机自启）" "Reading HUD: ON (AutoStart)"
            return 0
        fi
        log_msg "initctl start failed, falling back to manual background start"
    fi

    show_toast "阅读时长浮层：已开启" "Reading HUD: ON"
    (
        exec 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- 2>/dev/null
        if command -v setsid >/dev/null 2>&1; then
            setsid /bin/sh "$EXT_DIR/bin/hud-daemon.sh" </dev/null >/dev/null 2>&1 &
        else
            /bin/sh "$EXT_DIR/bin/hud-daemon.sh" </dev/null >/dev/null 2>&1 &
        fi
    ) </dev/null >/dev/null 2>&1
    return 0
}

do_diag() {
    TODAY="$(date +%Y-%m-%d)"
    FW_VER="$(get_firmware_summary)"
    find_touch_device || true

    if is_running; then
        RUN_PID=""
        IFS= read -r RUN_PID < "$PID_FILE" 2>/dev/null || true
        RUN_STATE="running (pid=${RUN_PID})"
        RUN_SHORT_ZH="运行中"
        RUN_SHORT_EN="ON"
    else
        RUN_STATE="stopped"
        RUN_SHORT_ZH="已停止"
        RUN_SHORT_EN="OFF"
    fi

    if is_touch_watcher_running; then
        TW_PID=""
        IFS= read -r TW_PID < "$TOUCH_PID_FILE" 2>/dev/null || true
        TW_STATE="alive (pid=${TW_PID})"
    else
        TW_STATE="stopped"
    fi

    if has_upstart_job; then
        UP_RAW="$(initctl status "$UPSTART_NAME" 2>&1 || true)"
        UP_STATE="installed (${UP_RAW:-unknown})"
    else
        UP_STATE="not installed"
    fi

    if [ -x "$FBINK" ]; then
        FBINK_STATE="OK ($FBINK)"
    else
        FBINK_STATE="MISSING ($FBINK)"
    fi

    if [ -n "$HUD_FONT" ] && [ -f "$HUD_FONT" ]; then
        FONT_STATE="OK ($HUD_FONT)"
    else
        FONT_STATE="BUILTIN (no TTF found)"
    fi

    if [ -r "$UPSTREAM_TSV" ]; then
        UP_SEC="$(read_upstream_today_sec "$TODAY" 2>/dev/null || echo "INVALID")"
        UP_SIG="$(get_upstream_sig)"
        SRC_STATE="upstream ($UPSTREAM_TSV, today=${UP_SEC}s, sig=${UP_SIG})"
        SRC_SHORT_ZH="上游"
        SRC_SHORT_EN="upstream"
    else
        LOC_SEC="$(read_local_today_sec "$TODAY" 2>/dev/null || echo "INVALID")"
        SRC_STATE="standalone ($LOCAL_DAILY_TSV, today=${LOC_SEC}s)"
        SRC_SHORT_ZH="独立"
        SRC_SHORT_EN="local"
    fi

    if [ -n "$TOUCH_DEV" ] && [ -r "$TOUCH_DEV" ]; then
        TOUCH_STATE="OK ($TOUCH_DEV, watcher=${TW_STATE})"
        IDLE_STATE="${IDLE_PAUSE_SEC}s (enabled)"
        TOUCH_SHORT="touch:OK"
    else
        TOUCH_STATE="NONE (watcher=${TW_STATE})"
        IDLE_STATE="disabled (no touch device)"
        TOUCH_SHORT="touch:NONE"
    fi

    read_hud_hidden
    if [ "$HUD_HIDDEN" -eq 1 ]; then
        VIS_STATE="hidden (timing ON)"
    else
        VIS_STATE="visible"
    fi

    DIAG_OUT="$(cat <<EOF
=== Kindle Reading HUD v${HUD_VERSION} Diagnostics ===
Timestamp:     $(date '+%Y-%m-%d %H:%M:%S')
Daemon:        ${RUN_STATE}
AutoStart:     ${UP_STATE}
Firmware:      ${FW_VER}
Language:      ${ACTIVE_LANG} (${LANG_SOURCE})
Visibility:    ${VIS_STATE} (tap_hide=${TAP_FOOTER_HIDE})
FBInk:         ${FBINK_STATE}
Font:          ${FONT_STATE} (${ACTIVE_FONT_PX}px)
Screen:        ${SCREEN_W}x${SCREEN_H} (ori=${SCREEN_ORIENT:-U}, y=${BOT_Y}, h=${ACTIVE_BOT_H}, bm=${ACTIVE_BOT_BOTTOM_MARGIN}, margin=${EFFECTIVE_SIDE_MARGIN})
Data Source:   ${SRC_STATE}
Touch Device:  ${TOUCH_STATE}
Idle Pause:    ${IDLE_STATE}
Session Reset: ${SESSION_RESET_SEC}s
Poll Interval: read=${READ_POLL_SEC}s / upstream=${UPSTREAM_POLL_SEC}s
EOF
)"
    printf '%s\n' "$DIAG_OUT"

    if [ -d "$DATA_DIR" ]; then
        {
            printf '%s\n' "$DIAG_OUT"
            if [ -r "$HUD_LOG" ]; then
                printf '\n--- Recent hud.log (last 10 lines) ---\n'
                tail -n 10 "$HUD_LOG" 2>/dev/null || true
            fi
        } > "${DIAG_FILE}.tmp" 2>/dev/null && mv "${DIAG_FILE}.tmp" "$DIAG_FILE" 2>/dev/null || rm -f "${DIAG_FILE}.tmp" 2>/dev/null || true
    fi

    show_toast "诊断：${RUN_SHORT_ZH} | ${SRC_SHORT_ZH} | ${TOUCH_SHORT}" "Diag: ${RUN_SHORT_EN} | ${SRC_SHORT_EN} | ${TOUCH_SHORT}"
    return 0
}

do_install_autostart() {
    {
        echo "=== Install Reading HUD Upstart Autostart @ $(date '+%Y-%m-%d %H:%M:%S') ==="
        if ! command -v mntroot >/dev/null 2>&1 || ! command -v initctl >/dev/null 2>&1; then
            echo "ERROR: mntroot or initctl not found"
            show_toast "开机自启失败：缺少 mntroot/initctl" "AutoStart FAIL: no mntroot/initctl"
            return 1
        fi

        # Always guarantee rootfs returns to read-only even on unexpected error
        trap 'mntroot ro >/dev/null 2>&1 || true' EXIT INT TERM

        do_stop

        echo "Mounting rootfs rw..."
        if ! mntroot rw; then
            echo "ERROR: mntroot rw failed"
            show_toast "开机自启失败：无法挂载根分区" "AutoStart FAIL: mntroot rw"
            trap - EXIT INT TERM
            return 1
        fi

        WRITE_OK=1
        if ! cat <<'EOF' > "${UPSTART_CONF}.tmp"; then
description "Kindle Reading HUD overlay daemon"

start on framework_ready
stop on stopping framework

respawn
respawn limit 5 60
console none

script
    export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    i=0
    while [ ! -r /mnt/us/extensions/reading-hud/bin/hud-daemon.sh ] && [ "$i" -lt 30 ]; do
        sleep 1
        i=$((i + 1))
    done
    [ -r /mnt/us/extensions/reading-hud/bin/hud-daemon.sh ] || exit 0
    exec /bin/sh /mnt/us/extensions/reading-hud/bin/hud-daemon.sh
end script
EOF
            echo "ERROR: failed to write ${UPSTART_CONF}.tmp"
            WRITE_OK=0
        elif ! chmod 644 "${UPSTART_CONF}.tmp"; then
            echo "ERROR: chmod 644 failed on ${UPSTART_CONF}.tmp"
            WRITE_OK=0
        elif ! mv "${UPSTART_CONF}.tmp" "$UPSTART_CONF"; then
            echo "ERROR: mv to ${UPSTART_CONF} failed"
            WRITE_OK=0
        elif [ ! -s "$UPSTART_CONF" ]; then
            echo "ERROR: ${UPSTART_CONF} is missing or empty after write"
            WRITE_OK=0
        fi

        if [ "$WRITE_OK" -ne 1 ]; then
            rm -f "${UPSTART_CONF}.tmp" 2>/dev/null || true
            sync
            mntroot ro || true
            trap - EXIT INT TERM
            log_msg "ERROR: autostart install failed (unable to write $UPSTART_CONF)"
            show_toast "开机自启失败：写入系统配置失败" "AutoStart FAIL: write conf"
            return 1
        fi

        sync

        echo "Mounting rootfs ro..."
        if ! mntroot ro; then
            echo "ERROR: mntroot ro failed after writing $UPSTART_CONF"
            trap - EXIT INT TERM
            log_msg "ERROR: autostart install failed (mntroot ro failed)"
            show_toast "开机自启失败：根分区未恢复只读" "AutoStart FAIL: mntroot ro"
            return 1
        fi
        trap - EXIT INT TERM

        echo "Reloading upstart & starting job..."
        initctl reload-configuration 2>&1 || true
        # On FW 5.18~5.20, reload-configuration may time out while Upstart loads new .conf via inotify.
        # Poll briefly until initctl recognizes the job before calling initctl start.
        j=0
        while [ "$j" -lt 6 ]; do
            initctl status "$UPSTART_NAME" >/dev/null 2>&1 && break
            usleep 500000 2>/dev/null || sleep 1
            j=$((j + 1))
        done
        initctl stop "$UPSTART_NAME" 2>&1 || true
        initctl start "$UPSTART_NAME" 2>&1 || true
        sleep 1
        STATUS_OUT="$(initctl status "$UPSTART_NAME" 2>&1 || true)"
        echo "initctl status: $STATUS_OUT"
        ls -la "$UPSTART_CONF" 2>&1 || true

        case "$STATUS_OUT" in
            *running*)
                log_msg "autostart installed and running ($STATUS_OUT)"
                show_toast "开机自启：已安装并运行" "HUD AutoStart: OK & RUNNING"
                return 0
                ;;
            *stop/waiting*|*waiting*)
                log_msg "ERROR: autostart conf written but job did not start ($STATUS_OUT)"
                show_toast "开机自启失败：已写入但未启动" "AutoStart FAIL: not running"
                return 1
                ;;
            *)
                log_msg "ERROR: autostart install failed (status=$STATUS_OUT)"
                show_toast "开机自启失败：Upstart 未识别" "AutoStart FAIL: unknown job"
                return 1
                ;;
        esac
    } >> "$AUTOSTART_LOG" 2>&1
}

do_uninstall_autostart() {
    {
        echo "=== Uninstall Reading HUD Upstart Autostart @ $(date '+%Y-%m-%d %H:%M:%S') ==="
        do_stop
        if [ -f "$UPSTART_CONF" ]; then
            if ! command -v mntroot >/dev/null 2>&1; then
                echo "ERROR: mntroot not found"
                show_toast "移除自启失败：缺少 mntroot" "Remove AutoStart FAIL: no mntroot"
                return 1
            fi
            trap 'mntroot ro >/dev/null 2>&1 || true' EXIT INT TERM
            RM_OK=1
            if ! mntroot rw; then
                echo "ERROR: mntroot rw failed"
                RM_OK=0
            elif ! rm -f "$UPSTART_CONF"; then
                echo "ERROR: rm -f $UPSTART_CONF failed"
                RM_OK=0
            fi
            sync
            RO_OK=1
            if ! mntroot ro; then
                echo "ERROR: mntroot ro failed after uninstall"
                RO_OK=0
            fi
            trap - EXIT INT TERM
            if [ "$RM_OK" -ne 1 ] || [ -f "$UPSTART_CONF" ]; then
                log_msg "ERROR: failed to remove $UPSTART_CONF"
                show_toast "移除自启失败：无法删除配置" "Remove AutoStart FAIL"
                return 1
            fi
            if [ "$RO_OK" -ne 1 ]; then
                log_msg "ERROR: autostart removed but mntroot ro failed"
                show_toast "移除自启失败：根分区未恢复只读" "Remove AutoStart FAIL: mntroot ro"
                return 1
            fi
            command -v initctl >/dev/null 2>&1 && initctl reload-configuration 2>&1 || true
        fi
        log_msg "autostart removed"
        show_toast "开机自启：已移除" "HUD AutoStart: REMOVED"
        return 0
    } >> "$AUTOSTART_LOG" 2>&1
}

case "$1" in
    start)
        do_start
        ;;
    stop)
        do_stop
        log_msg "stopped via controller"
        show_toast "阅读时长浮层：已停止" "Reading HUD: OFF"
        ;;
    toggle)
        if is_running; then
            do_stop
            log_msg "toggled OFF"
            show_toast "阅读时长浮层：已停止" "Reading HUD: OFF"
        else
            do_start
        fi
        ;;
    status)
        read_hud_hidden
        if is_running; then
            PID=""
            IFS= read -r PID < "$PID_FILE" 2>/dev/null || true
            if [ "$HUD_HIDDEN" -eq 1 ]; then
                show_toast "阅读时长浮层：运行中（已隐藏 · PID $PID）" "HUD: ON (Hidden · PID $PID)"
            elif has_upstart_job; then
                show_toast "阅读时长浮层：运行中（自启 · PID $PID）" "HUD: ON (AutoStart · PID $PID)"
            else
                show_toast "阅读时长浮层：运行中（PID $PID）" "HUD: ON (PID $PID)"
            fi
        else
            show_toast "阅读时长浮层：已停止" "Reading HUD: STOPPED"
        fi
        ;;
    hide)
        set_hud_hidden 1
        log_msg "visibility -> hidden (via controller)"
        show_toast "阅读时长浮层：已隐藏（继续计时）" "Reading HUD: Hidden (Timing ON)"
        ;;
    show)
        set_hud_hidden 0
        log_msg "visibility -> visible (via controller)"
        show_toast "阅读时长浮层：已恢复显示" "Reading HUD: Visible"
        ;;
    diag)
        do_diag
        ;;
    install-autostart)
        do_install_autostart
        ;;
    uninstall-autostart)
        do_uninstall_autostart
        ;;
    *)
        echo "Usage: $0 {start|stop|toggle|status|hide|show|diag|install-autostart|uninstall-autostart}" >&2
        exit 1
        ;;
esac

exit $?
