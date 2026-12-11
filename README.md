# Odoo Local Labs

An isolated Odoo 18 lab for developing ZenERP addons on Linux: Devenv supervises native PostgreSQL 17 and the existing rootless Podman OCI image. No Odoo source checkout, image rebuild, Nginx, VM, systemd or production access is required.

## Runtime contract

- Image: full ID in `odoo-image.lock`, local-only (`--pull=never`), linux/amd64, customized Odoo 18 release 20260609 with AFIP/pyafipws dependencies.
- Nixpkgs: revision pinned in `devenv.yaml`, matching the infrastructure pin. Devenv generates `devenv.lock` on first evaluation; review and commit it.
- PostgreSQL 17: 127.0.0.1:55432, database `odoo18_test`, non-superuser role `zen_odoo_dev`, SCRAM over TCP. This is a NEW cluster, not the previous lab's PostgreSQL on 5432.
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

The lab does not discover or copy any existing databases. Export a trusted **sanitized** Odoo 18 custom-format PostgreSQL dump (`pg_dump -Fc`) and matching sanitized filestore directory separately. Remove production credentials, payment/fiscal integrations, webhooks, mail, personal data and scheduled jobs before use. Disabling cron is insufficient to stop manual or synchronous outbound requests. Use sandbox accounts and review custom modules. Do not mount live production filestore paths.

For an empty lab only:

    devenv up -d postgres
    devenv shell
    odoo-db-restore /path/to/sanitized.dump /path/to/sanitized-filestore
    exit
    devenv up

The second argument is the contents of the original per-database filestore directory, not its parent. It is optional only for a database without file-backed attachments. The helper restores to the fixed lab DB with no original ownership/ACLs, never overwrites a nonempty DB, requires an explicit confirmation, and copies the filestore to the matching new database name. It does not sanitize automatically. An interrupted/failed restore leaves a marker that blocks subsequent startup; inspect using `odoo-db-restore-status` and reconcile manually, preserving the source dump. No automatic drop/reset is implemented. For Odoo ZIP backups, extract/convert to a trusted PostgreSQL custom dump and matching filestore using a separate safe procedure; ZIP is not accepted by this helper.

To export a lab database later, stop Odoo first, run `pg_dump -Fc` against this lab using the explicit loopback connection above, and copy the matching filestore under `$DEVENV_STATE/odoo/filestore/odoo18_test`. Keep dumps and data outside Git.

## Validation

    bash -n scripts/lab.sh
    devenv shell
    odoo-doctor
    exit
    devenv up
    curl -fsS http://127.0.0.1:8069/web/health

Check `devenv processes status`, the web login, module installation/update and persistence across restart. Verify local listeners with `ss -ltn`. This repository has no CI workflows and does not consume GitHub Actions minutes. The actual image, mounts, addon dependencies, DB and Devenv lock need local acceptance on the workstation.

References: [Devenv processes](https://devenv.sh/processes/), [PostgreSQL service](https://devenv.sh/services/postgres/), [Odoo 18 CLI](https://www.odoo.com/documentation/18.0/developer/reference/cli.html), [Podman run](https://docs.podman.io/en/stable/markdown/podman-run.1.html).
