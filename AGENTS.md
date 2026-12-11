# Local lab contract

- This repository is a development harness, never production infrastructure.
- Use the full pinned OCI image ID and --pull=never; do not build, pull, prune or retag images automatically.
- Use the workstation's rootless Podman, native Nix PostgreSQL 17 and Devenv. No sudo, Docker Compose, Nginx, VM or systemd changes.
- Only loopback HTTP 8069 and PostgreSQL 55432; database odoo18_test is private to this lab. Never connect to or change the previous lab or production.
- Keep the five mount targets from zen-nixos-infra. Do not mount unrelated directories or change addon source repositories without authorization.
- Never commit actual credentials, certificates, dumps, filestore or workstation-specific paths. Use synthetic/sanitized data and sandbox integrations; no actual payments, fiscal documents, mail or webhooks.
- Stop the Odoo process before install/update/test/restore; tests can modify data, use a disposable lab database. Never delete data or reset state without explicit authorization.
- Before changes: bash -n scripts/lab.sh. Local acceptance: devenv shell, odoo-doctor, devenv up, authenticated SQL and /web/health. Do not claim runtime tests passed unless executed.

- ZIP restores use PostgreSQL's local psql and Odoo's native neutralize command. Do not bypass the review marker; inspect and neutralize custom integrations and personal data before approval. Do not automatically download or read production data over SSH.

- Run odoo-db-audit before approving a restored DB. The approval command must rerun the offline, read-only addon/dependency audit and fail closed; warnings need review. Do not equate an audit pass with safe integrations or successful ORM startup.
