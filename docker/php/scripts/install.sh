#!/bin/sh
set -eu

# -----------------------------------------------------------------------------
# Automated, idempotent Magento Open Source installer.
# - Reads sensitive values exclusively from Docker secrets (/run/secrets/*).
# - Safe to execute repeatedly (e.g., on every `docker compose down && up`):
#   skips installation when already installed and database state is valid.
# -----------------------------------------------------------------------------

APP_ROOT="/var/www/html"
ENV_FILE="${APP_ROOT}/app/etc/env.php"
SENTINEL="${APP_ROOT}/app/etc/.installed"

# Helper to read a secret file safely without trailing newlines
read_secret() {
    secret_path="/run/secrets/$1"
    if [ ! -r "${secret_path}" ]; then
        echo "ERROR: Missing or unreadable secret file: ${secret_path}" >&2
        exit 1
    fi
    tr -d '\r\n' < "${secret_path}"
}

DB_HOST="${DB_HOST:-mariadb}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-magento}"
DB_USER="${DB_USER:-magento}"
DB_PASSWORD="$(read_secret db_password)"

OPENSEARCH_HOST="${OPENSEARCH_HOST:-opensearch}"
OPENSEARCH_PORT="${OPENSEARCH_PORT:-9200}"
OPENSEARCH_INDEX_PREFIX="${OPENSEARCH_INDEX_PREFIX:-magento2}"

VALKEY_HOST="${VALKEY_HOST:-valkey}"
VALKEY_PORT="${VALKEY_PORT:-6379}"
VALKEY_PASSWORD="$(read_secret valkey_password)"

APP_DOMAIN="${APP_DOMAIN:-localhost}"
HTTPS_PORT="${HTTPS_PORT:-443}"
ADMIN_FRONTNAME="${ADMIN_FRONTNAME:-manage}"
ADMIN_USER="${ADMIN_USER:-admin}"
ADMIN_FIRSTNAME="${ADMIN_FIRSTNAME:-Store}"
ADMIN_LASTNAME="${ADMIN_LASTNAME:-Admin}"
ADMIN_EMAIL="${ADMIN_EMAIL:-admin@example.com}"
ADMIN_PASSWORD="$(read_secret admin_password)"

MAGE_LANGUAGE="${MAGE_LANGUAGE:-en_US}"
MAGE_CURRENCY="${MAGE_CURRENCY:-USD}"
MAGE_TIMEZONE="${MAGE_TIMEZONE:-UTC}"

# Build canonical HTTPS base URL (omit :443 when using default HTTPS port)
if [ "${HTTPS_PORT}" = "443" ]; then
    BASE_URL="https://${APP_DOMAIN}/"
else
    BASE_URL="https://${APP_DOMAIN}:${HTTPS_PORT}/"
fi

# Note: PHP CLI needs shell/process functions disabled only in FPM? Wait: php.ini sets
# disable_functions globally; Magento CLI (setup:di:compile, etc.) does NOT need shell_exec
# except in rare cases. Pass -d disable_functions="" only if strictly required.
MAGENTO_PHP="php -d memory_limit=2G -d disable_functions="

cd "${APP_ROOT}"

# Verify DB table existence using PDO (no mysql client binary needed in runtime image)
db_has_core_config() {
    DB_HOST="${DB_HOST}" DB_PORT="${DB_PORT}" DB_NAME="${DB_NAME}" \
    DB_USER="${DB_USER}" DB_PASSWORD="${DB_PASSWORD}" \
    php -r '
        $dsn = sprintf("mysql:host=%s;port=%s;dbname=%s;charset=utf8mb4", getenv("DB_HOST"), getenv("DB_PORT"), getenv("DB_NAME"));
        try {
            $pdo = new PDO($dsn, getenv("DB_USER"), getenv("DB_PASSWORD"), [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]);
            $stmt = $pdo->query("SHOW TABLES LIKE \"core_config_data\"");
            exit($stmt && $stmt->fetchColumn() ? 0 : 1);
        } catch (Throwable $e) {
            fwrite(STDERR, "DB check failed: " . $e->getMessage() . "\n");
            exit(2);
        }
    '
}

if [ -f "${SENTINEL}" ] && [ -f "${ENV_FILE}" ]; then
    if db_has_core_config; then
        echo "[installer] Magento is already installed and database is initialized. Skipping reinstall."
        exit 0
    else
        echo "[installer] ERROR: ${ENV_FILE} and sentinel exist, but core_config_data table is missing." >&2
        echo "[installer] Refusing to overwrite app/etc or reinstall automatically to protect data." >&2
        exit 1
    fi
fi

# Guard against half-initialized state where env.php exists without sentinel
if [ -f "${ENV_FILE}" ] && [ ! -f "${SENTINEL}" ]; then
    if db_has_core_config; then
        echo "[installer] Found existing env.php and database tables without sentinel; finalizing setup safely..."
    else
        echo "[installer] ERROR: Partial installation detected (env.php exists without initialized DB)." >&2
        exit 1
    fi
else
    echo "[installer] Running fresh Magento Open Source installation for ${BASE_URL}..."
    ${MAGENTO_PHP} bin/magento setup:install \
        --base-url="${BASE_URL}" \
        --use-secure=1 \
        --use-secure-admin=1 \
        --use-rewrites=1 \
        --db-host="${DB_HOST}:${DB_PORT}" \
        --db-name="${DB_NAME}" \
        --db-user="${DB_USER}" \
        --db-password="${DB_PASSWORD}" \
        --backend-frontname="${ADMIN_FRONTNAME}" \
        --admin-firstname="${ADMIN_FIRSTNAME}" \
        --admin-lastname="${ADMIN_LASTNAME}" \
        --admin-email="${ADMIN_EMAIL}" \
        --admin-user="${ADMIN_USER}" \
        --admin-password="${ADMIN_PASSWORD}" \
        --language="${MAGE_LANGUAGE}" \
        --currency="${MAGE_CURRENCY}" \
        --timezone="${MAGE_TIMEZONE}" \
        --search-engine="opensearch" \
        --opensearch-host="${OPENSEARCH_HOST}" \
        --opensearch-port="${OPENSEARCH_PORT}" \
        --opensearch-index-prefix="${OPENSEARCH_INDEX_PREFIX}" \
        --opensearch-timeout=15 \
        --cleanup-database \
        --no-interaction
fi

echo "[installer] Configuring Valkey 9 for default cache (db 0), full-page cache (db 1), and sessions (db 2)..."
${MAGENTO_PHP} bin/magento setup:config:set --no-interaction \
    --cache-backend=valkey \
    --cache-backend-valkey-server="${VALKEY_HOST}" \
    --cache-backend-valkey-port="${VALKEY_PORT}" \
    --cache-backend-valkey-db=0 \
    --cache-backend-valkey-password="${VALKEY_PASSWORD}" \
    --page-cache=valkey \
    --page-cache-valkey-server="${VALKEY_HOST}" \
    --page-cache-valkey-port="${VALKEY_PORT}" \
    --page-cache-valkey-db=1 \
    --page-cache-valkey-password="${VALKEY_PASSWORD}" \
    --session-save=redis \
    --session-save-redis-host="${VALKEY_HOST}" \
    --session-save-redis-port="${VALKEY_PORT}" \
    --session-save-redis-db=2 \
    --session-save-redis-password="${VALKEY_PASSWORD}" \
    --session-save-redis-log-level=4 \
    --session-save-redis-disable-locking=1

echo "[installer] Disabling interactive 2FA modules for self-contained local/review stack (re-enable with SMTP/TOTP in production)..."
DISABLE_MODULES=""
for mod in Magento_TwoFactorAuth Magento_AdminAdobeImsTwoFactorAuth; do
    if ${MAGENTO_PHP} bin/magento module:status "${mod}" 2>/dev/null | grep -qi "enabled"; then
        DISABLE_MODULES="${DISABLE_MODULES} ${mod}"
    fi
done
if [ -n "${DISABLE_MODULES}" ]; then
    # shellcheck disable=SC2086
    ${MAGENTO_PHP} bin/magento module:disable ${DISABLE_MODULES} --no-interaction
fi

echo "[installer] Switching to production mode and compiling DI + static assets..."
# Enforce canonical HTTPS base URLs and hardened cookie/HSTS settings
# (Note: SameSite=Lax is enforced via php.ini session.cookie_samesite)
${MAGENTO_PHP} bin/magento config:set --lock-env web/secure/base_url "${BASE_URL}"
${MAGENTO_PHP} bin/magento config:set --lock-env web/unsecure/base_url "${BASE_URL}"
${MAGENTO_PHP} bin/magento config:set --lock-env web/cookie/cookie_httponly 1
${MAGENTO_PHP} bin/magento config:set --lock-env web/secure/enable_hsts 1
${MAGENTO_PHP} bin/magento config:set --lock-env web/secure/enable_upgrade_insecure 1
# Disable admin login captcha lockout surprise? Keep Magento's built-in admin lockout enabled!

${MAGENTO_PHP} bin/magento deploy:mode:set production --skip-compilation
${MAGENTO_PHP} bin/magento setup:di:compile
${MAGENTO_PHP} bin/magento setup:static-content:deploy -f --jobs=2 "${MAGE_LANGUAGE}" --area=frontend --theme=Magento/luma
${MAGENTO_PHP} bin/magento setup:static-content:deploy -f --jobs=2 "${MAGE_LANGUAGE}" --area=adminhtml --theme=Magento/backend

echo "[installer] Running initial indexers and flushing cache..."
${MAGENTO_PHP} bin/magento indexer:reindex
${MAGENTO_PHP} bin/magento cache:enable
${MAGENTO_PHP} bin/magento cache:flush

# Record successful completion timestamp
date -u +"%Y-%m-%dT%H:%M:%SZ" > "${SENTINEL}"
chmod 0644 "${SENTINEL}"

echo "[installer] Magento installation complete."
echo "[installer] Storefront: ${BASE_URL}"
echo "[installer] Admin URL:  ${BASE_URL}${ADMIN_FRONTNAME}"
