# Odoo Local Labs

An isolated Odoo 18 lab for developing ZenERP addons on Linux: Devenv supervises native PostgreSQL 17 and the existing rootless Podman OCI image. No Odoo source checkout, image rebuild, Nginx, VM, systemd or production access is required.

## Runtime contract

- Image: full ID in `odoo-image.lock`, local-only (`--pull=never`), linux/amd64, customized Odoo 18 release 20260609 with AFIP/pyafipws dependencies.
- Nixpkgs: revision pinned in `devenv.yaml`, matching the infrastructure pin. Devenv generates `devenv.lock` on first evaluation; review and commit it.
- PostgreSQL 17: 127.0.0.1:55432, database `odoo18_test`, non-superuser role `zen_odoo_dev`, SCRAM over TCP. The same role can connect to the local maintenance database `postgres` for Odoo's startup database-existence query; no extra role privileges are granted by this rule. Other databases and remote TCP clients remain rejected. This is a NEW cluster, not the previous lab's PostgreSQL on 5432.
- Odoo: http://127.0.0.1:8069, host networking, non-root keep-id mapping, read-only image and addon mounts, writable local filestore/cache. Workers and cron disabled, proxy mode off, `--dev=all`. Host networking is not network isolation: the process can reach other host services and the Internet.
- State persists under `$DEVENV_STATE` (normally .devenv), outside Git. Local passwords in the tracked INI are deliberately public test values; use only on a trusted single-user workstation, never real production data or credentials.

## Setup (Devenv 2.3+)

Use the existing Podman installation as the normal user; do not use sudo. Verify `devenv version`, `podman info` and `podman image inspect $(cat odoo-image.lock)`. If the image is missing, import the approved OCI archive manually with `podman load -i /path/to/image.tar` and verify the ID. No registry fallback.

From the repository root:

    devenv shell
    odoo-configure /absolute/path/to/zenerp-modules
    odoo-doctor
    exit
    devenv up

The first full start initializes the empty lab DB with base (no demo data). Subsequent starts preserve it. Do not start the full environment before a planned first restore; start postgres only instead. Open http://127.0.0.1:8069/web/login?db=odoo18_test. For a freshly initialized Odoo DB, the default admin login/password is admin/admin; change it locally. Stop with Ctrl-C in the owning foreground session or `devenv processes down` for detached processes.

If 8069 is occupied by an old lab, stop that lab yourself before starting this one. The launcher refuses a port collision; it never stops unrelated services.

## Addon correspondence

`odoo-configure` stores the workstation root in ignored `config/addons-root.local`. It expects this relative layout (addon manifests must be directly under each addon root, e.g. root/my_module/__manifest__.py):

| Local relative path | Container path |
| --- | --- |
| third_party-modules | /mnt/extra-addons |
| internal-modules | /mnt/zen-addons |
| external-modules/arca-integration | /mnt/afip-addons |
| external-modules/qztray-integration | /mnt/qztray-addons |
| external-modules/mercado_pago-integration | /mnt/mp-addons |

The third-party to extra mapping is inferred from the production contract, not a verified inventory of production addon revisions. Theme modules are not mounted separately because there is no corresponding production mount. If a required theme or another extra module is actually deployed, reconcile its source and mount explicitly. The base Odoo addons are inside the OCI image. No source repository is cloned, modified or copied. QZ certificates are an empty private state directory by default; use test-only certificates if needed.

Edits in the host addon directories appear immediately inside the container. Read-only mounts prevent Odoo from modifying your source. Use a module upgrade for schema/view/security changes when required; reload/restart for Python changes. Dev all is for local development only, not a guarantee that all changes reload automatically.

## Module development

With the environment running, stop only Odoo (leave postgres active):

    devenv processes stop odoo
    devenv shell
    odoo-install my_module
    odoo-update my_module
    odoo-test my_module
    odoo-shell
    exit
    devenv processes start odoo

Run only the operation you need. Tests install/update the target module and can alter the lab database; use a disposable fixture. For SQL diagnostics:

    devenv shell
    PGPASSWORD=odoo-lab-local-only psql -h 127.0.0.1 -p 55432 -U zen_odoo_dev -d odoo18_test
    exit

## Restore an existing local database

For a trusted Odoo 18 database-manager ZIP (includes SQL and filestore), place the archive in ignored `backups/` or use an absolute path. Keep the original unchanged and restrict filesystem access. Do not start the full lab first.

    devenv up -d postgres
    devenv shell
    odoo-db-restore-status
    odoo-db-restore backups/client.zip

The restore checks the Odoo 18 manifest and archive paths, extracts SQL/filestore into a private temporary directory, restores SQL into the fixed empty `odoo18_test` database using `psql` with ON_ERROR_STOP and one transaction, then moves the filestore and invokes Odoo's native `neutralize` CLI. It never drops/replaces a database. A failed or interrupted restore leaves a marker blocking startup; inspect via `odoo-db-restore-status`. Do not remove that marker or delete the cluster without investigating. Only use trusted backups: SQL is executable code.

**Before starting Odoo**, review the restored data and custom integrations (AFIP/ARCA, Mercado Pago, QZ Tray, email, webhooks, external APIs and personal data). Native neutralization does not anonymize personal data or guarantee that third-party addons are disabled. Use SQL diagnostics on the local database to inspect and remove production secrets, disable external actions, and use sandbox credentials. A review marker blocks Odoo startup, ORM shell and module operations until you explicitly confirm the review:

    odoo-db-audit
    # Review/neutralize custom integrations separately, then:
    odoo-db-approve
    exit
    devenv processes down
    devenv up

### Preflight module audit

`odoo-db-audit` reads active and pending module metadata with a read-only SQL transaction. It checks configured and effective addon paths, module discovery and manifests using the actual Odoo loader, dependencies (including transitive and recorded DB dependencies), Python/binary requirements through Odoo's dependency checker, and duplicate module names. It runs with the pinned OCI image, identical addon bind mounts and UID/GID, network disabled, read-only persistent data, and no HTTP or ORM registry. Required missing/ambiguous/uninstallable modules or unsatisfied dependencies fail; version differences, pending states and unused duplicates warn. `odoo-db-approve` repeats this audit and retains the review marker if it fails. A passing audit does not prove registry/schema compatibility or integration safety; no automatic update or install occurs. Review warnings and neutralize custom integrations manually before approval.

The PostgreSQL server can remain running in the background. If your Devenv version requires it, stop the postgres-only supervisor before launching the full stack using `devenv processes down`; data persists. Never use real customer credentials or allow real payment/fiscal operations from this lab.

The existing alternative for a trusted **sanitized** PostgreSQL custom-format dump (`pg_dump -Fc`) plus matching filestore remains available:

    odoo-db-restore /path/to/sanitized.dump /path/to/sanitized-filestore

That path expects already sanitized data. The second argument is the contents of the original per-database filestore directory, not its parent. Omit it only when no file-backed attachments exist.

To export a lab database later, stop Odoo first, run `pg_dump -Fc` against this lab using the explicit loopback connection above, and copy the matching filestore under `$DEVENV_STATE/odoo/filestore/odoo18_test`. Keep dumps and data outside Git.

## Validation

    bash -n scripts/lab.sh
    python3 -m unittest discover -s tests -v
    devenv shell
    odoo-doctor
    exit
    devenv up
    curl -fsS http://127.0.0.1:8069/web/health

Check `devenv processes status`, the web login, module installation/update and persistence across restart. Verify local listeners with `ss -ltn`. This repository has no CI workflows and does not consume GitHub Actions minutes. The actual image, mounts, addon dependencies, DB and Devenv lock need local acceptance on the workstation.

References: [Devenv processes](https://devenv.sh/processes/), [PostgreSQL service](https://devenv.sh/services/postgres/), [Odoo 18 CLI](https://www.odoo.com/documentation/18.0/developer/reference/cli.html), [Podman run](https://docs.podman.io/en/stable/markdown/podman-run.1.html).
