#!/bin/sh
set -eu

export APP_DOMAIN="${APP_DOMAIN:-localhost}"
export HTTPS_PORT="${HTTPS_PORT:-443}"
export ADMIN_FRONTNAME="${ADMIN_FRONTNAME:-manage}"

if [ "${HTTPS_PORT}" = "443" ]; then
    export HTTPS_REDIRECT_SUFFIX=""
else
    export HTTPS_REDIRECT_SUFFIX=":${HTTPS_PORT}"
fi

# Ensure writable config dir exists on tmpfs mount
mkdir -p /tmp/conf.d

# Substitute ONLY explicit variables so nginx runtime variables ($uri, $host, etc.) stay intact
envsubst '${APP_DOMAIN} ${HTTPS_PORT} ${HTTPS_REDIRECT_SUFFIX} ${ADMIN_FRONTNAME}' \
    < /etc/nginx/templates/default.conf.template \
    > /tmp/conf.d/default.conf

# Validate config before exec
nginx -t -c /etc/nginx/nginx.conf
exec nginx -g "daemon off;" -c /etc/nginx/nginx.conf
