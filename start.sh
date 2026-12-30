#!/bin/bash
set -e

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$DIR"

ACTION="${1:-start}"
PID_FILE="/tmp/macbar.pid"

case "$ACTION" in
    stop)
        pkill -x macbar 2>/dev/null || true
        rm -f "$PID_FILE"
        echo "stopped"
        exit 0
        ;;
    status)
        if pgrep -x macbar > /dev/null; then
            echo "running (pid $(pgrep -x macbar | head -n1))"
        else
            echo "stopped"
        fi
        exit 0
        ;;
    start|restart)
        pkill -x macbar 2>/dev/null || true
        sleep 0.3
        if [ ! -x ./macbar ]; then
            echo "binary not found, run 'make' first" >&2
            exit 1
        fi
        nohup ./macbar > /tmp/macbar.log 2>&1 &
        echo $! > "$PID_FILE"
        sleep 0.5
        if pgrep -x macbar > /dev/null; then
            echo "started (pid $(cat "$PID_FILE"))"
        else
            echo "failed to start" >&2
            cat /tmp/macbar.log >&2
            exit 1
        fi
        ;;
    *)
        echo "usage: $0 [start|stop|restart|status]" >&2
        exit 1
        ;;
esac
