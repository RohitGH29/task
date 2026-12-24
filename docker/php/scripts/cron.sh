#!/bin/sh
set -eu

# -----------------------------------------------------------------------------
# Non-root Magento cron runner.
# Runs `bin/magento cron:run` every 60 seconds as www-data without requiring
# a root crond daemon. Writes a heartbeat timestamp for Docker healthcheck.
# -----------------------------------------------------------------------------

APP_ROOT="/var/www/html"
HEARTBEAT="/tmp/cron-heartbeat"
INTERVAL="${CRON_INTERVAL_SECONDS:-60}"
STOP=0

trap 'STOP=1' TERM INT

echo "[cron] Starting Magento cron loop (interval: ${INTERVAL}s, uid=$(id -u))"

while [ "${STOP}" -eq 0 ]; do
    date +%s > "${HEARTBEAT}"
    php -d memory_limit=512M -d disable_functions= "${APP_ROOT}/bin/magento" cron:run || \
        echo "[cron] WARNING: cron:run exited non-zero at $(date -u +%Y-%m-%dT%H:%M:%SZ)" >&2

    # Sleep in 1s increments so SIGTERM exits promptly
    i=0
    while [ "${i}" -lt "${INTERVAL}" ] && [ "${STOP}" -eq 0 ]; do
        sleep 1
        i=$((i + 1))
    done
done

echo "[cron] Received termination signal, exiting cleanly."
