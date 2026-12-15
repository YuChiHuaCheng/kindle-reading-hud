#!/bin/sh
# Kindle Reading HUD v1.2.1 - Controller (start / stop / toggle / status / install-autostart / uninstall-autostart)

. /mnt/us/extensions/reading-hud/bin/hud-lib.sh

UPSTART_NAME="reading-hud"
UPSTART_CONF="/etc/upstart/${UPSTART_NAME}.conf"
AUTOSTART_LOG="$DATA_DIR/autostart.log"

ensure_dirs
load_config

has_upstart_job() {
    [ -f "$UPSTART_CONF" ] && command -v initctl >/dev/null 2>&1
}

is_running() {
    if [ -f "$PID_FILE" ]; then
        PID="$(cat "$PID_FILE" 2>/dev/null)"
        if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
            return 0
        fi
    fi
    return 1
}

kill_manual_procs() {
    if [ -f "$TOUCH_PID_FILE" ]; then
        TPID="$(cat "$TOUCH_PID_FILE" 2>/dev/null)"
        [ -n "$TPID" ] && kill "$TPID" 2>/dev/null
        rm -f "$TOUCH_PID_FILE"
    fi
    if [ -f "$PID_FILE" ]; then
        PID="$(cat "$PID_FILE" 2>/dev/null)"
        if [ -n "$PID" ]; then
            kill "$PID" 2>/dev/null
            usleep 250000 2>/dev/null || sleep 1
            kill -0 "$PID" 2>/dev/null && kill -9 "$PID" 2>/dev/null
        fi
        rm -f "$PID_FILE"
    fi
    # Sweep any lingering legacy PoC or stray hud-daemon/touch_watcher processes in RAM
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
    rm -f "$RUNTIME_ENV" "$LAST_TOUCH_FILE"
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
            show_toast "Reading HUD: ON (AutoStart)"
            return 0
        fi
        log_msg "initctl start failed, falling back to manual background start"
    fi

    show_toast "Reading HUD: ON"
    (
        exec 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- 2>/dev/null
        if command -v setsid >/dev/null 2>&1; then
            setsid /bin/sh "$EXT_DIR/bin/hud-daemon.sh" </dev/null >/dev/null 2>&1 &
        else
            /bin/sh "$EXT_DIR/bin/hud-daemon.sh" </dev/null >/dev/null 2>&1 &
        fi
    ) </dev/null >/dev/null 2>&1
}

do_install_autostart() {
    {
        echo "=== Install Reading HUD Upstart Autostart @ $(date '+%Y-%m-%d %H:%M:%S') ==="
        if ! command -v mntroot >/dev/null 2>&1 || ! command -v initctl >/dev/null 2>&1; then
            echo "ERROR: mntroot or initctl not found"
            show_toast "Autostart FAIL: no mntroot/initctl"
            return 1
        fi

        # Always guarantee rootfs returns to read-only even on unexpected error
        trap 'mntroot ro >/dev/null 2>&1 || true' EXIT INT TERM

        do_stop

        echo "Mounting rootfs rw..."
        if ! mntroot rw; then
            echo "ERROR: mntroot rw failed"
            show_toast "Autostart FAIL: mntroot rw"
            return 1
        fi

        cat <<'EOF' > "${UPSTART_CONF}.tmp"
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
        chmod 644 "${UPSTART_CONF}.tmp"
        mv "${UPSTART_CONF}.tmp" "$UPSTART_CONF"
        sync

        echo "Mounting rootfs ro..."
        mntroot ro || true
        trap - EXIT INT TERM

        echo "Reloading upstart & starting job..."
        initctl reload-configuration 2>&1 || true
        initctl stop "$UPSTART_NAME" 2>&1 || true
        initctl start "$UPSTART_NAME" 2>&1 || true
        sleep 1
        STATUS_OUT="$(initctl status "$UPSTART_NAME" 2>&1 || true)"
        echo "initctl status: $STATUS_OUT"
        ls -la "$UPSTART_CONF" 2>&1 || true

        case "$STATUS_OUT" in
            *running*)
                log_msg "autostart installed and running ($STATUS_OUT)"
                show_toast "HUD Autostart: OK & RUNNING"
                return 0
                ;;
            *)
                log_msg "autostart installed; status=$STATUS_OUT"
                show_toast "HUD Autostart: Installed"
                return 0
                ;;
        esac
    } >> "$AUTOSTART_LOG" 2>&1
}

do_uninstall_autostart() {
    {
        echo "=== Uninstall Reading HUD Upstart Autostart @ $(date '+%Y-%m-%d %H:%M:%S') ==="
        do_stop
        if [ -f "$UPSTART_CONF" ] && command -v mntroot >/dev/null 2>&1; then
            trap 'mntroot ro >/dev/null 2>&1 || true' EXIT INT TERM
            mntroot rw && rm -f "$UPSTART_CONF" && sync
            mntroot ro || true
            trap - EXIT INT TERM
            command -v initctl >/dev/null 2>&1 && initctl reload-configuration 2>&1 || true
        fi
        log_msg "autostart removed"
        show_toast "HUD Autostart: REMOVED"
    } >> "$AUTOSTART_LOG" 2>&1
}

case "$1" in
    start)
        do_start
        ;;
    stop)
        do_stop
        log_msg "stopped via controller"
        show_toast "Reading HUD: OFF"
        ;;
    toggle)
        if is_running; then
            do_stop
            log_msg "toggled OFF"
            show_toast "Reading HUD: OFF"
        else
            do_start
        fi
        ;;
    status)
        if is_running; then
            PID="$(cat "$PID_FILE" 2>/dev/null)"
            if has_upstart_job; then
                show_toast "HUD: RUNNING (AutoStart, pid $PID)"
            else
                show_toast "HUD: RUNNING (pid $PID)"
            fi
        else
            show_toast "Reading HUD: STOPPED"
        fi
        ;;
    install-autostart)
        do_install_autostart
        ;;
    uninstall-autostart)
        do_uninstall_autostart
        ;;
    *)
        echo "Usage: $0 {start|stop|toggle|status|install-autostart|uninstall-autostart}"
        exit 1
        ;;
esac

exit 0
