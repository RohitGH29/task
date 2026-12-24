# Security Note — Top Three Remaining Risks

This stack is hardened for container isolation, least privilege, secret hygiene, HTTPS termination, and image vulnerabilities (0 High/Critical in both custom images). Below are the **three biggest remaining risks** if this stack were deployed to production today, along with the production mitigations.

---

## 1. Unencrypted Internal Service Traffic & OpenSearch Without Auth

**Risk.** Inside the `backend` Docker network (`internal: true`, unreachable from the host, `nginx`, or internet), traffic between `php-fpm`/`cron` and MariaDB, Valkey, and OpenSearch is plaintext, and OpenSearch runs with `DISABLE_SECURITY_PLUGIN=true`. If an attacker gains code execution inside `php-fpm` or compromises the Docker host, they can read or modify the database, sessions, and search indices—or execute arbitrary queries against OpenSearch without credentials.

**Production mitigation.**
- Enable the **OpenSearch Security plugin** with TLS and least-privilege RBAC users (dedicated index-writer role for Magento, read-only role for storefront if split).
- Enforce **TLS/mTLS** on MariaDB (`REQUIRE SSL`, dedicated app user restricted to DML—no `DROP`/`ALTER` at runtime), Valkey (`tls-port`, ACL users scoped per logical DB/command), and OpenSearch.
- Enforce pod/workload-level egress policies (Kubernetes `NetworkPolicy` or service mesh mTLS) and segment `cron`/admin workers away from public checkout workloads.

---

## 2. Host-Disk Secrets, Self-Signed TLS & Missing Edge / Admin Controls

**Risk.** Runtime secrets and the TLS private key are bind-mounted from `./secrets/` on host disk (mode `0644` inside a `0700` parent directory so non-root container UIDs can read them). The TLS certificate is self-signed (no CA trust chain or automatic expiry rotation). Additionally, there is no WAF/CDN/DDoS protection in front of nginx, and because this build uses the raw `magento/magento2` GitHub release archive, `Magento_TwoFactorAuth` is not bundled and admin access relies solely on URL obscurity, nginx rate limiting, and password strength.

**Production mitigation.**
- Replace file-based secrets with a **secrets manager** (AWS Secrets Manager, GCP Secret Manager, or HashiCorp Vault) using short-lived dynamic credentials, KMS encryption at rest, automated rotation, and Kubernetes `fsGroup` / CSI secret injection.
- Terminate public TLS with **CA-issued, auto-rotated certificates** (ACM or Let's Encrypt/cert-manager) behind a **CDN + WAF** (e.g., Cloudflare or AWS WAF) with bot management and OWASP CRS rules.
- Install/enable **TOTP/WebAuthn 2FA** (via `repo.magento.com` Composer packages with BuildKit secrets) and restrict the admin frontname to a **corporate VPN / Zero-Trust proxy** (SSO + IP allowlist).

---

## 3. Single-Host Architecture, Upstream Data-Tier CVEs & Limited Observability

**Risk.** All services run on a single VM with no high availability, failover, or off-host backups (`skip_log_bin` is enabled in MariaDB to conserve disk space), creating both an availability single point of failure and high data-loss risk. The unmodified upstream `mariadb:12.3.4` (31 High, 1 Critical) and `opensearchproject/opensearch:3.10.1` (10 High, 2 Critical) images carry known CVEs in bundled tooling/libraries, and logs remain local to Docker without centralized alerting or runtime anomaly detection.

**Production mitigation.**
- Move stateful tiers to **managed, Multi-AZ services** (RDS/Aurora MariaDB/MySQL, Amazon OpenSearch Service, ElastiCache for Valkey) with encrypted **automated daily snapshots + binlog PITR** and scheduled restore drills.
- Run stateless `nginx` and `php-fpm` containers across multiple availability zones with signed images (Cosign/Sigstore), SBOMs, automated rebuild pipelines (Dependabot/Renovate + scheduled Trivy gates), and rapid adoption of patched upstream releases.
- Ship structured logs, metrics, and traces to a **centralized SIEM/observability platform** with alerting on HTTP 429/5xx spikes, failed admin logins, and cron lag, paired with runtime threat detection (e.g., Falco/eBPF) on immutable host nodes.
