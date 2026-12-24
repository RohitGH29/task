# Hardened Magento Open Source 2.4.9 Docker Stack

A production-oriented, hardened **Magento Open Source 2.4.9** stack built with a custom multi-stage PHP-FPM Dockerfile, Docker Compose, isolated networks, non-root containers, Docker secrets, TLS-terminating nginx, automated idempotent installation, dedicated cron container, CI image scanning, and verified zero High/Critical CVEs in both custom images.

---

## Architecture

```mermaid
flowchart LR
    Client["Client (Browser / API)"] -->|":80 -> 301 / :443 HTTPS"| Nginx["nginx 1.30.9 (uid 101, ro)"]
    Nginx -->|"FastCGI :9000 (frontend net)"| PHP["php-fpm 8.5.14 (uid 82, ro)"]
    PHP -->|"backend (internal: true)"| DB["MariaDB 12.3.4 (uid 999)"]
    PHP -->|"backend (internal: true)"| OS["OpenSearch 3.10.1 (uid 1000)"]
    PHP -->|"backend (internal: true)"| VK["Valkey 9.2.2 (uid 999, ro)"]
    Cron["cron (same PHP image, uid 82, ro)"] -->|"backend (internal: true)"| DB
    Cron -->|"backend (internal: true)"| OS
    Cron -->|"backend (internal: true)"| VK
    Init["installer (one-shot, uid 82, ro)"] -->|"backend (internal: true)"| DB
    Init -->|"backend (internal: true)"| OS
    Init -->|"backend (internal: true)"| VK
```

- **Two isolated networks:**
  - `frontend`: Connects **only** `nginx` ↔ `php-fpm`. `nginx` cannot route to MariaDB, OpenSearch, or Valkey.
  - `backend` (`internal: true`): Connects PHP workloads to MariaDB, OpenSearch, and Valkey with no host ports and no outbound internet access.
- **Only web ports published:** `80` (HTTP → 301 redirect to HTTPS) and `443` (HTTPS TLS 1.2/1.3).
- **Minimal nginx filesystem:** Only `magento_pub_static` and `magento_pub_media` are mounted into `nginx` (`:ro`). Zero PHP source code, `vendor/`, `var/`, or `app/etc/env.php` exist inside the `nginx` container.
- **Named volumes for persistence:** `mariadb_data`, `opensearch_data`, `valkey_data`, `magento_app_etc`, `magento_var`, `magento_generated`, `magento_pub_media`, `magento_pub_static`.

---

## Quick Start (Clean Clone)

### Prerequisites

- Docker Engine with Compose v2 (`docker compose`) and Buildx enabled
- `bash` and `openssl` (used by `./scripts/init-secrets.sh`)
- At least **4–6 GiB RAM** available to Docker (default JVM heap for OpenSearch is `-Xms512m -Xmx512m`)
- Linux host kernel setting for OpenSearch:
  ```bash
  sudo sysctl -w vm.max_map_count=262144
  # Persist across reboots:
  echo "vm.max_map_count=262144" | sudo tee /etc/sysctl.d/99-opensearch.conf
  ```

### Start the Stack

```bash
# 1. Copy placeholder configuration and adjust APP_DOMAIN if not using localhost
cp .env.example .env

# 2. Generate random secrets & self-signed ECDSA TLS cert under ./secrets/ (gitignored)
./scripts/init-secrets.sh

# 3. Build images, wait for dependencies, auto-install Magento, and start all services
docker compose up -d --build --wait --wait-timeout 600

# 4. Inspect service health
docker compose ps -a
```

First startup compiles PHP extensions, downloads & verifies Magento 2.4.9, installs production Composer dependencies (with targeted security updates), runs `bin/magento setup:install`, configures Valkey 9, compiles DI, deploys static content, and reindexes OpenSearch (typically ~5 minutes total on a 2-vCPU VM).

Subsequent restarts (`docker compose down && docker compose up -d --wait`) skip installation automatically and preserve all data.

### Access the Storefront & Admin Panel

- **Storefront:** `https://<APP_DOMAIN>/` (default `https://localhost/`) — accept the self-signed certificate warning in a browser or use `curl -k`.
- **Admin panel:** `https://<APP_DOMAIN>/manage` (configurable via `ADMIN_FRONTNAME` in `.env`).
- **Admin username:** `admin` (`ADMIN_USER` in `.env`).
- **Admin password:**
  ```bash
  cat ./secrets/admin_password.txt && echo
  ```

---

## Version Choices & Rationale

All versions are selected directly from Adobe's official system requirements matrix for **Magento Open Source 2.4.9** (checked on [Experience League](https://experienceleague.adobe.com/en/docs/commerce-operations/installation-guide/system-requirements), December 2026):

| Component | Adobe 2.4.9 Matrix | Pinned Image / Source | Why Chosen |
|---|---|---|---|
| **Magento Open Source** | `2.4.9` | `magento/magento2` tag `2.4.9` (SHA-256 verified) | Current major release with regular support through May 2029, Symfony 7.4 LTS, and native Valkey support. Built from the official GitHub release archive so clean clones need no `repo.magento.com` keys (optional BuildKit secret still supported for private packages). |
| **PHP-FPM** | `8.5` | `php:8.5.14-fpm-alpine3.25` | Official tested PHP major for 2.4.9; Alpine 3.25 minimizes image size (683 MB incl. vendor) and OS CVE surface (0 OS CVEs). Built-in OPcache enabled. |
| **Composer** | `2.10` | `composer:2.10.3` (builder stage only) | Matches Adobe's tested Composer version; excluded completely from the runtime image. |
| **nginx** | `1.30` | `nginx:1.30.9-alpine3.24` | Matches Adobe's tested nginx version; minimal hardened non-root image (123 MB, 0 total Trivy CVEs). |
| **Database** | `MariaDB 12.3` (recommended) | `mariadb:12.3.4` | Adobe's explicitly recommended MariaDB version for 2.4.9; lower memory footprint than MySQL 8.4 on single-host VMs. |
| **Search Engine** | `OpenSearch 3` | `opensearchproject/opensearch:3.10.1` | Required search backend for Magento 2.4.9 (Elasticsearch deprecated/dropped). Tuned to `512m` heap for modest hosts. |
| **Cache & Sessions** | `Valkey 9` | `valkey/valkey:9.2.2-alpine3.25` | BSD-licensed Redis successor natively supported by Magento 2.4.9 (`--cache-backend=valkey`, `--page-cache=valkey`). Separate logical DBs: `0` default cache, `1` full-page cache, `2` sessions. `0` High/Critical Trivy CVEs. |

### Why a Dedicated `cron` Container?

Instead of installing a root `crond` daemon or supervisor inside `php-fpm`, cron runs as a separate service reusing the **exact same `magento-php:2.4.9` image** with entrypoint `/usr/local/bin/magento-cron`:
- One process per container; runs strictly as non-root `www-data` (UID 82) with `read_only: true` and `cap_drop: [ALL]`.
- Scales cleanly: multiple `php-fpm` replicas can run without duplicating cron execution.
- Independent logs (`docker compose logs cron`), graceful `SIGTERM` shutdown, and a heartbeat-based Docker health check.

---

## Security Hardening Summary

1. **Multi-stage Dockerfile ([`docker/php/Dockerfile`](docker/php/Dockerfile)):**
   - Compilers, headers (`$PHPIZE_DEPS`, `*-dev`, `linux-headers`), and Composer never enter the final runtime stage.
   - Application source is owned by `root:www-data` (immutable to PHP workers); only runtime volumes (`app/etc`, `var`, `generated`, `pub/media`, `pub/static`) are writable by UID 82.
   - Runs targeted `composer update --no-dev` within Magento 2.4.9's semver constraints to patch 23 High/Critical CVEs down to **0**.
   - Hardened [`php.ini`](docker/php/php.ini): `expose_php=Off`, `display_errors=Off`, `disable_functions` blocking shell/process calls in FPM, `session.cookie_httponly=1`, `session.cookie_secure=1`, `session.cookie_samesite=Lax`.
2. **Non-root & dropped privileges:** All 6 long-running containers run non-root with `cap_drop: [ALL]` and `no-new-privileges:true` (verified `CapEff=0000000000000000`, `NoNewPrivs=1`). `nginx`, `php-fpm`, `cron`, `installer`, and `valkey` run with `read_only: true` root filesystems and `noexec,nosuid` tmpfs mounts.
3. **Secrets hygiene:**
   - `.env`, `secrets/`, `auth.json`, `*.key`, `*.crt`, and `server-details.txt` are excluded via `.gitignore` and `.dockerignore`.
   - Passwords and TLS keys are mounted via Docker Compose `secrets:` (`/run/secrets/*`), never baked into image layers or passed in env vars (Valkey injects `requirepass` into a `0600` tmpfs config file so it never appears in `ps` argv).
   - Optional private Composer credentials (`repo.magento.com`) can be supplied at build time via BuildKit secret without touching any layer:
     ```bash
     DOCKER_BUILDKIT=1 docker build \
       --secret id=composer_auth,src=./auth.json \
       -t magento-php:2.4.9 ./docker/php
     ```
4. **Hardened nginx ([`docker/nginx/default.conf.template`](docker/nginx/default.conf.template)):**
   - HTTP → HTTPS `301` redirect; TLS 1.2/1.3 only; `server_tokens off`; deduplicated security headers (`HSTS`, `X-Frame-Options`, `X-Content-Type-Options`, `Referrer-Policy`, `Permissions-Policy`).
   - Exposes only `pub/static` and `pub/media` (`:ro`). Uses `try_files $uri /index.php$is_args$args;` (no `$uri/`) because `pub/index.php` lives only in `php-fpm`.
   - Explicitly blocks `/app`, `/vendor`, `/var`, `/setup`, `/update`, `/pub/`, dotfiles, private media directories, and any `*.php`/`*.phtml`/`*.phar`/script execution inside `/media/` and `/static/` (HTTP `403`).
   - Rate-limits admin login `POST` requests (`5r/m`, `burst=5`, HTTP `429`) directly before `fastcgi_pass` (avoiding `rewrite ... last`, which runs before nginx's `preaccess` `limit_req` phase).
5. **Scan report & security note:**
   - Trivy report: [`docs/trivy-report.md`](docs/trivy-report.md) (raw output: [`docs/trivy-results.txt`](docs/trivy-results.txt))
   - Top 3 remaining risks & production mitigations: [`docs/security-note.md`](docs/security-note.md)

---

## Verification Results

All brief checks were executed against a live deployment on Ubuntu 24.04 (2 vCPU, 7.7 GiB RAM; ~2.2 GiB steady-state memory usage across all containers):

| Check | Result |
|---|---|
| Storefront HTTPS (`/`), HTTP→HTTPS redirect | `301` → `HTTP/2 200` (`1.01s` cold, `0.22s` warm Valkey FPC), static CSS/JS `200` |
| Security headers (no duplicates, no `X-Powered-By`, no nginx version) | Single `Strict-Transport-Security`, `X-Frame-Options`, `X-Content-Type-Options`, `Referrer-Policy`, `Permissions-Policy` |
| Admin panel (`/manage`) & REST token | `HTTP 200` (`<title>Magento Admin</title>`), admin bearer token issued |
| Product created via Admin API appears in storefront search | `DEVOPS-TEST-001` ("Nebula Quantum Widget") indexed in `magento2_product_1_v4` (OpenSearch 3.10.1) and returned on `/catalogsearch/result/?q=Nebula` |
| `docker compose down && docker compose up -d --wait` | Installer logged `Magento is already installed and database is initialized. Skipping reinstall.`; `app/etc/env.php` install timestamp unchanged; product & search survived |
| Cron running | `cron_schedule`: 15 `success`, 277 `pending` |
| Valkey auth & logical DB isolation | Unauthenticated `PING` → `NOAUTH`; `db0` (942 keys), `db1` (14 FPC keys), `db2` (2 session keys) |
| Non-root & dropped caps | UIDs `101`/`82`/`82`/`999`/`1000`/`999`; `CapDrop=[ALL]`, `CapEff=0000000000000000`, `NoNewPrivs=1` on all 6 running services |
| Network isolation & published ports | Host listens only on `22`, `80`, `443`; `nginx` cannot reach `mariadb:3306`, `opensearch:9200`, or `valkey:6379` |
| Upload PHP execution & path blocks | Real `pub/media/rce_probe.php` → `403` (not executed); `/app/etc/env.php`, `/composer.json`, `/setup/`, `/.env`, `/vendor/autoload.php`, `/auth.json` → `403` |
| Admin login rate limit (10 rapid `POST /manage`) | `302 302 302 302 302 302 429 429 429 429` |
| Trivy image scans (`HIGH,CRITICAL`) | `magento-php:2.4.9`: **0 / 0** (down from 23), 0 secrets; `magento-nginx:1.30.9`: **0 / 0**, 0 secrets |

---

## CI Pipeline & Zero-Downtime Deployment

- **CI ([`.github/workflows/ci.yml`](.github/workflows/ci.yml)):** On every push/PR, validates `docker compose config`, builds both custom images with Buildx cache, and fails the build if Trivy finds any fixable `HIGH` or `CRITICAL` vulnerability.
- **Zero-downtime deployment strategy:**
  1. **Build immutable, version-tagged artifacts in CI** (include compiled `generated/` and versioned `pub/static/version<TS>/` assets) and push to a container registry after Trivy + signing gates pass.
  2. **Expand-and-contract DB migrations:** Apply backwards-compatible schema changes first (`setup:upgrade` from a single release job while old pods serve traffic). Perform breaking drops/renames only in a follow-up release.
  3. **Blue/green or rolling cutover:** Start the new `php-fpm` + `nginx` task set alongside the old one, wait for `/fpm-ping` and `/health_check.php` readiness probes, warm OPcache + key FPC pages, then shift load-balancer traffic atomically. Because sessions live in Valkey (`db 2`) and media resides on shared object storage (S3 in production), active shoppers stay logged in during cutover.
  4. **Drain & rollback:** Keep the previous immutable image tag running for fast LB rollback; scale down old tasks only after active requests drain and error/latency SLOs hold. Re-run `cron` as a singleton after cutover.

---

## Known Limitations

- **Self-signed TLS certificate:** Browsers show a trust warning until replaced with CA-issued certificates (e.g., Let's Encrypt or ACM).
- **OpenSearch security plugin disabled (`DISABLE_SECURITY_PLUGIN=true`):** Isolated on the `backend` (`internal: true`) network with zero host ports, but plaintext/unauthenticated internally; enable OpenSearch Security + TLS in production (see [`docs/security-note.md`](docs/security-note.md)).
- **Raw `magento/magento2` GitHub release archive omits Composer-only extras:** `Magento_TwoFactorAuth` and `Magento_AdminAdobeImsTwoFactorAuth` are not bundled in the GitHub source tarball (unlike `repo.magento.com` metapackages). Install and enforce TOTP/WebAuthn 2FA in production.
- **Bind-mounted host secret files (`0644` inside `0700` dir):** Used so non-root container UIDs (`82`, `101`, `999`) can read `/run/secrets/*` portably in Docker Compose without root init containers. Use a secrets manager / CSI driver with `fsGroup` in production.
- **Single-host deployment & MariaDB `skip_log_bin`:** Binary logging is disabled to conserve disk on small VMs; no HA, off-host backups, or PITR.
- **Upstream `mariadb` / `opensearch` images:** Run with `read_only: false` (data/temp dirs managed by upstream entrypoints) and carry upstream image CVEs documented in [`docs/trivy-report.md`](docs/trivy-report.md).
- **Vendor patch updates run via `composer update` at build time:** Convenient for patching CVEs cleanly without maintaining a forked `composer.lock`, but introduces minor build drift over time. In production, commit a reviewed, patched `composer.lock` and automate bumps with Renovate/Dependabot.
- **Image upgrades changing `vendor/` packages:** Because `generated/` is a persistent named volume, clear `generated/code/* generated/metadata/*` and re-run `bin/magento setup:di:compile` when upgrading an image with updated Composer packages (or move DI compilation into immutable release images).
- **Host kernel prerequisite:** Requires `vm.max_map_count=262144` on Linux for OpenSearch.

---

## Operations Cheat Sheet

```bash
# View logs
docker compose logs -f nginx php-fpm cron

# Check cron schedule status
docker compose exec mariadb mariadb -u root -p"$(cat secrets/db_root_password.txt)" \
  -D magento -e "SELECT status, COUNT(*) FROM cron_schedule GROUP BY status;"

# Flush Magento cache / reindex
docker compose exec php-fpm php -d memory_limit=512M -d disable_functions= bin/magento cache:flush
docker compose exec php-fpm php -d memory_limit=1G -d disable_functions= bin/magento indexer:reindex

# Recompile DI after upgrading vendor packages in php-fpm image
docker compose exec php-fpm sh -c \
  "rm -rf generated/code/* generated/metadata/* && php -d memory_limit=2G -d disable_functions= bin/magento setup:di:compile"

# Rotate generated secrets and TLS cert (note: rotating DB/Valkey passwords requires updating existing data volumes)
./scripts/init-secrets.sh --force
```

---

## Repository Layout

```text
.
├── .dockerignore
├── .env.example              # Non-secret placeholder configuration only
├── .gitignore                # Blocks .env, secrets/, auth.json, *.key/*.crt, server-details.txt
├── .github/workflows/ci.yml  # Compose lint + image builds + Trivy High/Critical gate
├── docker-compose.yml        # Full hardened stack (7 services, 2 networks, 8 named volumes)
├── docker/
│   ├── mariadb/custom.cnf    # MariaDB 12.3 hardening & InnoDB sizing
│   ├── nginx/                # Hardened non-root nginx 1.30.9 image, config & template
│   ├── php/                  # Multi-stage PHP 8.5 + Composer 2.10 + Magento 2.4.9 Dockerfile & scripts
│   └── valkey/valkey.conf    # Hardened Valkey 9.2 config (dangerous commands disabled)
├── scripts/init-secrets.sh   # Idempotent generator for ./secrets/ and self-signed ECDSA TLS cert
├── docs/
│   ├── security-note.md      # 1-page summary of top 3 remaining risks & production fixes
│   ├── trivy-report.md       # Before/after Trivy analysis & upstream CVE notes
│   └── trivy-results.txt     # Verbatim Trivy CLI scan output
└── README.md
```

---

## Credits & References

- **Official base images:** `php:8.5.14-fpm-alpine3.25`, `composer:2.10.3`, `nginx:1.30.9-alpine3.24`, `mariadb:12.3.4`, `opensearchproject/opensearch:3.10.1`, `valkey/valkey:9.2.2-alpine3.25`.
- **Magento Open Source 2.4.9:** Official [`magento/magento2`](https://github.com/magento/magento2) release tag `2.4.9` (SHA-256 verified) and its `nginx.conf.sample` used as the routing reference for `/static/`, `/media/`, and allowed PHP entry points.
- **System requirements:** [Adobe Experience League — System Requirements](https://experienceleague.adobe.com/en/docs/commerce-operations/installation-guide/system-requirements).
- **Security scanning:** [Aqua Security Trivy](https://github.com/aquasecurity/trivy).
