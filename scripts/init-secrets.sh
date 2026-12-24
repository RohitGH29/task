#!/usr/bin/env bash
set -euo pipefail

# -----------------------------------------------------------------------------
# Generates strong random secrets and a self-signed TLS certificate into ./secrets/
# (gitignored & dockerignored). Safe to run multiple times: existing files are
# never overwritten unless --force is passed.
# -----------------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
SECRETS_DIR="${PROJECT_ROOT}/secrets"
TLS_DIR="${SECRETS_DIR}/tls"
FORCE=0

if [[ "${1:-}" == "--force" ]]; then
    FORCE=1
fi

# Read APP_DOMAIN from .env if present, else fall back to env or localhost
APP_DOMAIN="${APP_DOMAIN:-}"
if [[ -z "${APP_DOMAIN}" && -f "${PROJECT_ROOT}/.env" ]]; then
    APP_DOMAIN="$(grep -E '^APP_DOMAIN=' "${PROJECT_ROOT}/.env" | head -n1 | cut -d'=' -f2- | tr -d ' "\r' || true)"
fi
APP_DOMAIN="${APP_DOMAIN:-localhost}"

mkdir -p "${SECRETS_DIR}" "${TLS_DIR}"
# Restrict host-level traversal so other local users on the host cannot read ./secrets
chmod 0700 "${SECRETS_DIR}"
chmod 0755 "${TLS_DIR}"

gen_secret() {
    local name="$1"
    local path="${SECRETS_DIR}/${name}.txt"
    if [[ -f "${path}" && "${FORCE}" -eq 0 ]]; then
        echo "[init-secrets] Keeping existing ${path}"
        return
    fi
    # Alphanumeric + safe symbols so passwords work cleanly across MariaDB, Valkey, and Magento CLI
    # (Magento admin password requires uppercase, lowercase, digit, and >= 7 chars)
    local raw
    raw="$(openssl rand -base64 36 | tr -dc 'A-Za-z0-9' | head -c 28)"
    printf 'Mg9!%s' "${raw}" > "${path}"
    # Mode 0644 inside a 0700 parent dir allows non-root container UIDs (82, 101, 999)
    # to read their explicitly mounted /run/secrets/<name> file without running as root.
    chmod 0644 "${path}"
    echo "[init-secrets] Generated ${path}"
}

gen_secret "db_root_password"
gen_secret "db_password"
gen_secret "valkey_password"
gen_secret "admin_password"

CERT_PATH="${TLS_DIR}/tls.crt"
KEY_PATH="${TLS_DIR}/tls.key"

if [[ -f "${CERT_PATH}" && -f "${KEY_PATH}" && "${FORCE}" -eq 0 ]]; then
    echo "[init-secrets] Keeping existing self-signed TLS certificate for ${APP_DOMAIN}"
else
    # Build SAN list supporting domain, localhost, and loopback (and IP if APP_DOMAIN is an IPv4)
    if [[ "${APP_DOMAIN}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        SAN="IP:${APP_DOMAIN},DNS:localhost,IP:127.0.0.1"
    else
        SAN="DNS:${APP_DOMAIN},DNS:localhost,IP:127.0.0.1"
    fi

    openssl req -x509 -nodes -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
        -days 365 \
        -subj "/CN=${APP_DOMAIN}/O=Magento Docker Stack/C=US" \
        -addext "subjectAltName=${SAN}" \
        -addext "keyUsage=critical,digitalSignature,keyEncipherment" \
        -addext "extendedKeyUsage=serverAuth" \
        -keyout "${KEY_PATH}" \
        -out "${CERT_PATH}" >/dev/null 2>&1

    chmod 0644 "${CERT_PATH}" "${KEY_PATH}"
    echo "[init-secrets] Generated self-signed ECDSA TLS cert with SAN=${SAN}"
fi

echo "[init-secrets] Done. Admin login password is stored in ./secrets/admin_password.txt"
