# Trivy Vulnerability & Secret Scan Report

Scanned on **2026-12-24** using **Trivy v0.77.0** (`--scanners vuln,secret`). Verbatim CLI outputs are recorded in [`trivy-results.txt`](./trivy-results.txt).

## 1. Custom Application Images (Built by This Repository)

| Image | Target | Before Patch (HIGH / CRIT) | After Patch (HIGH / CRIT) | LOW / MED (After) | Secrets |
|---|---|---:|---:|---:|---:|
| `magento-nginx:1.30.9` | Alpine 3.24.4 | 0 / 0 | **0 / 0** | 0 / 0 | **0** |
| `magento-php:2.4.9` | Alpine 3.25.1 (OS) | 0 / 0 | **0 / 0** | 0 / 0 | **0** |
| `magento-php:2.4.9` | `lib/web/hugerte/package.json` | 0 / 0 | **0 / 0** | 0 / 0 | — |
| `magento-php:2.4.9` | `vendor/composer/installed.json` | 22 / 1 (23 total) | **0 / 0** | 1 / 0 | — |

### What Was Fixed

The initial scan of `magento-php:2.4.9` found **23 High/Critical vulnerabilities** (22 High, 1 Critical) inside Magento 2.4.9's pinned `composer.lock` dependencies:

- `mtdowling/jmespath.php` `2.8.0` → fixed in `>= 2.9.1` (1 Critical: `CVE-2026-54133`)
- `composer/composer` `2.9.5` → fixed in `>= 2.10.3` (5 High: `CVE-2026-40176`, `CVE-2026-40261`, `CVE-2026-45793`, `CVE-2026-59948`, `CVE-2026-84361`)
- `guzzlehttp/guzzle` `7.10.0` → fixed in `>= 7.15.2` (1 High: `CVE-2026-69246`)
- `phpseclib/phpseclib` `3.0.49` → fixed in `>= 3.0.52` (2 High: `CVE-2026-32935`, `CVE-2026-44167`)
- `symfony/cache`, `http-foundation`, `http-kernel`, `mailer`, `mime`, `yaml` `7.4.6/7` → fixed in `>= 7.4.19` (10 High)
- `web-token/jwt-framework` `4.1.3` → fixed in `>= 4.1.7` (2 High: `GHSA-3prj-6hqw-cm82`, `GHSA-jc38-x7x8-2xc8`)
- `webonyx/graphql-php` `15.30.2` → fixed in `>= 15.32.3` (2 High: `GHSA-fc86-6rv6-2jpm`, `GHSA-r7cg-qjjm-xhqq`)

All 12 packages fell cleanly within Magento 2.4.9's own `composer.json` semver constraints (`^2.2`, `^7.5`, `^3.0`, `^7.4`, `^4.0`, `^15.0`, or transitive). Updating them during the `app-builder` stage of [`docker/php/Dockerfile`](../docker/php/Dockerfile) followed by full DI recompilation and end-to-end verification reduced custom-image High/Critical vulnerabilities from **23 to 0** with **0 secrets**.

### Remaining Findings in Custom Images

- **High / Critical:** None (**0** across both `magento-php:2.4.9` and `magento-nginx:1.30.9`).
- **Low (accepted):** 1 finding in `magento-php:2.4.9` — `league/flysystem` `3.32.0` (`CVE-2026-102601`, fixed in `3.35.3`). Left intentionally unbumped after clearing High/Critical to avoid unnecessary transitive churn; can be included in the next scheduled dependency bump.

## 2. Unmodified Upstream Service Images (Informational)

| Upstream Image | HIGH | CRITICAL | Primary Affected Packages | Exposure / Mitigating Controls |
|---|---:|---:|---|---|
| `valkey/valkey:9.2.2-alpine3.25` | **0** | **0** | None | Internal-only network, password auth, non-root, read-only rootfs, `cap_drop: ALL` |
| `mariadb:12.3.4` | 31 | 1 | `stdlib` (30 Go helper CVEs), `login` (1), `passwd` (1) | Internal-only network (`internal: true`), no published ports, non-root UID 999, `cap_drop: ALL`, `no-new-privileges` |
| `opensearchproject/opensearch:3.10.1` | 10 | 2 | `guava` (6), `kafka-clients` (2), `jline-builtins` (2), `expat` (1), `jjwt-impl` (1) | Internal-only network (`internal: true`), no published ports, non-root UID 1000, `cap_drop: ALL`, `no-new-privileges` |

### Why Upstream Findings Remain

- **`mariadb:12.3.4` (Debian-based official image):** 30 of 32 findings come from Go `stdlib` inside bundled helper binaries rather than `mariadbd` itself, and 2 come from `login`/`passwd` (unreachable because the container runs non-root with `no-new-privileges` and no interactive shell/SSH). Mitigated in production by migrating to managed RDS/Aurora or tracking newer patch releases / UBI variants (`12.3.4-ubi10`).
- **`opensearchproject/opensearch:3.10.1` (official image):** Findings reside in bundled Java libraries (`guava`, `kafka-clients`, `jline-builtins`, `jjwt-impl`) and `expat` inside the upstream distribution. No host or internet access is possible (`backend` network has `internal: true`). In production, migrate to managed OpenSearch Service or monitor upstream patch tags.

## 3. Continuous Scanning & Image Layer Secret Audit

- [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) rebuilds both custom images on every push/PR and fails CI (`exit-code: "1"`) if any fixable `HIGH` or `CRITICAL` vulnerability is detected.
- `docker history --no-trunc` was audited for both custom images: **zero passwords, Composer keys, or TLS private keys** appear in any image layer (the only text match was upstream PHP's `--with-password-argon2` configure flag).
