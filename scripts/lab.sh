#!/usr/bin/env bash
set -euo pipefail

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[[ -n "${DEVENV_ROOT:-}" && -n "${DEVENV_STATE:-}" ]] || die "Run inside devenv shell."
root="$DEVENV_ROOT"
data="$DEVENV_STATE/odoo"
db=odoo18_test
role=zen_odoo_dev
port=55432
password=odoo-lab-local-only
http_port=8069
pending="$DEVENV_STATE/restore-pending"
review="$DEVENV_STATE/restore-review-required"
# A different checkout has a different container identity, never use --replace.
name="odoo-local-labs-$(printf '%s' "$root" | sha256sum | cut -c1-12)"

pod() { podman --remote=false "$@"; }
sql() {
  PGPASSWORD="$password" psql -X -w -h 127.0.0.1 -p "$port" -U "$role" -d "$db" -v ON_ERROR_STOP=1 "$@"
}
db_ready() {
  [[ "${PGPORT:-}" == "$port" && -n "${PGDATA:-}" && -f "$PGDATA/.devenv_initialized" ]] || return 1
  [[ -f "$PGDATA/postmaster.pid" && "$(sed -n '4p' "$PGDATA/postmaster.pid")" == "$port" ]] || return 1
  pg_ctl status -D "$PGDATA" >/dev/null 2>&1 || return 1
  sql -Atqc 'SELECT 1' >/dev/null || return 1
  # The server CLI checks for the target DB using the maintenance connection.
  PGPASSWORD="$password" psql -X -w -h 127.0.0.1 -p "$port" -U "$role" -d postgres -v ON_ERROR_STOP=1 -Atqc "SELECT 1 FROM pg_database WHERE datname = 'odoo18_test'" | grep -qx 1
}
check_db() { db_ready || die "Start this lab's PostgreSQL with devenv up -d postgres (port $port)."; }
db_kind() {
  sql -Atqc "SELECT CASE WHEN to_regclass('public.ir_module_module') IS NOT NULL THEN 'odoo' WHEN EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relkind IN ('r','p','v','m','S','f')) THEN 'unknown' ELSE 'empty' END"
}
no_pending() { [[ ! -e "$pending" ]] || die "Restore incomplete; inspect $pending before doing anything else."; }
stopped() {
  if pod container exists "$name"; then die "Stop this lab's Odoo first: devenv processes stop odoo"; fi
}
prepare_state() {
  umask 077
  mkdir -p "$data/pyafipws-cache" "$data/addons/18.0" "$data/filestore" "$DEVENV_STATE/qz-certs"
}
configure() {
  [[ $# == 1 && -d "$1" ]] || die "Usage: odoo-configure /absolute/path/to/zenerp-modules"
  local base
  base="$(realpath "$1")"
  [[ "$base" != *$'\n'* && "$base" != *:* && "$base" != *,* ]] || die "Unsupported path characters."
  local sub
  for sub in third_party-modules internal-modules external-modules/arca-integration external-modules/qztray-integration external-modules/mercado_pago-integration; do
    [[ -d "$base/$sub" ]] || die "Missing directory: $base/$sub"
  done
  (umask 077; printf '%s\n' "$base" > "$root/config/addons-root.local")
  printf 'Local addon root configured: %s\n' "$base"
}
prepare_mounts() {
  local base path target
  [[ -f "$root/config/addons-root.local" ]] || die "Run odoo-configure /path/to/zenerp-modules first."
  IFS= read -r base < "$root/config/addons-root.local"
  [[ "$base" == /* ]] || die "Addon root must be absolute."
  mounts=()
  while IFS='|' read -r path target; do
    [[ -d "$base/$path" && -r "$base/$path" && -x "$base/$path" ]] || die "Missing/inaccessible addon root: $base/$path"
    mounts+=(-v "$base/$path:$target:ro")
    if ! find "$base/$path" -mindepth 2 -maxdepth 2 -name __manifest__.py -print -quit | grep -q .; then
      printf 'WARN: no direct addon manifests found in %s; check directory layout\n' "$base/$path" >&2
    fi
  done <<'MAP'
third_party-modules|/mnt/extra-addons
internal-modules|/mnt/zen-addons
external-modules/arca-integration|/mnt/afip-addons
external-modules/qztray-integration|/mnt/qztray-addons
external-modules/mercado_pago-integration|/mnt/mp-addons
MAP
}
prepare_image() {
  [[ "$(id -u)" != 0 ]] || die "Run as your normal rootless user, not sudo."
  command -v podman >/dev/null || die "Install/enable the workstation's rootless Podman."
  [[ "$(pod info --format '{{.Host.Security.Rootless}}')" == true ]] || die "Podman is not rootless."
  IFS= read -r image < "$root/odoo-image.lock"
  [[ "$image" =~ ^[0-9a-f]{64}$ ]] || die "Invalid image ID lock."
  local actual
  actual="$(pod image inspect --format '{{.Id}}' "$image")" || die "Pinned local image missing; load the approved OCI archive."
  [[ "${actual#sha256:}" == "$image" ]] || die "Local image ID does not match lock."
  [[ "$(pod image inspect --format '{{.Os}}/{{.Architecture}}' "$image")" == linux/amd64 ]] || die "Expected linux/amd64."
  uid="$(pod run --rm --pull=never --image-volume=ignore --network=none --entrypoint=/usr/bin/id "$image" -u)"
  gid="$(pod run --rm --pull=never --image-volume=ignore --network=none --entrypoint=/usr/bin/id "$image" -g)"
  [[ "$uid" =~ ^[1-9][0-9]*$ && "$gid" =~ ^[1-9][0-9]*$ ]] || die "Expected a non-root image user."
}
prepare() {
  prepare_image
  prepare_mounts
  prepare_state
  opts=(--name "$name" --rm --pull=never --network=host
    --userns="keep-id:uid=$uid,gid=$gid" --user="$uid:$gid"
    --cap-drop=all --security-opt=no-new-privileges --read-only --stop-timeout=60
    --image-volume=ignore
    -v "$data:/var/lib/odoo:rw"
    -v "$root/config/odoo.conf:/etc/odoo/odoo.conf:ro"
    -v "$DEVENV_STATE/qz-certs:/etc/odoo/qz_certs:ro"
    "${mounts[@]}")
}
run_odoo() { pod run "${opts[@]}" --entrypoint=/usr/bin/odoo "$image" --config=/etc/odoo/odoo.conf "$@"; }
init_db() {
  case "$(db_kind)" in
    empty) run_odoo -i base --without-demo=all --no-http --stop-after-init ;;
    odoo) printf 'Odoo database already initialized; keeping it.\n' ;;
    *) die "Database not empty and not recognized as Odoo; refusing initialization." ;;
  esac
}
require_odoo() { [[ "$(db_kind)" == odoo ]] || die "Database is not initialized; run odoo-init."; }
check_module() { [[ $# == 1 && "$1" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] || die "Supply exactly one technical module name."; }
check_http_port() {
  python3 - "$http_port" <<'PY'
import socket, sys
with socket.socket() as sock:
    try:
        sock.bind(("127.0.0.1", int(sys.argv[1])))
    except OSError as exc:
        sys.exit(f"HTTP port occupied: {exc}")
PY
}
restore_zip() {
  [[ $# == 1 && -f "$1" ]] || die "Usage: odoo-db-restore backup.zip"
  [[ "$(db_kind)" == empty ]] || die "Restore only to an empty lab database."
  [[ ! -e "$data/filestore/$db" && ! -e "$review" ]] || die "Target filestore or review marker already exists."
  printf 'Restore trusted Odoo 18 ZIP into 127.0.0.1:%s/%s. Type RESTORE: ' "$port" "$db"
  read -r confirm
  [[ "$confirm" == RESTORE ]] || die "Cancelled."
  local staging
  umask 077
  staging="$(mktemp -d "$DEVENV_STATE/restore-zip.XXXXXXXX")"
  trap 'rm -rf -- "$staging_cleanup"' EXIT
  staging_cleanup="$staging"
  python3 "$root/scripts/extract-odoo-zip.py" "$1" "$staging"
  printf 'Incomplete ZIP restore of %s\n' "$db" > "$pending"
  # Trusted Odoo-produced SQL only. The fixed local role owns just this lab DB.
  sql --single-transaction -f "$staging/dump.sql"
  require_odoo
  if [[ -d "$staging/filestore" ]]; then
    mv -- "$staging/filestore" "$data/filestore/$db"
  fi
  # Neutralize standard Odoo modules without starting HTTP or loading the ORM registry.
  pod run "${opts[@]}" --entrypoint=/usr/bin/odoo "$image" neutralize --config=/etc/odoo/odoo.conf -d "$db"
  # Odoo neutralization does not cover every custom integration or anonymize PII.
  printf 'Review custom integrations, credentials, personal data and webhooks before allowing Odoo to start.\n' > "$review"
  rm -- "$pending"
  printf 'ZIP restored and Odoo neutralization completed. Review local data before running odoo-db-approve.\n'
}
audit_db() {
  check_db
  no_pending
  stopped
  require_odoo
  prepare
  # Only module names/versions/states/dependency metadata leave the DB.
  # The SELECT runs in a read-only transaction on the fixed local connection.
  local metadata
  metadata="$(sql -Atq -c "
    BEGIN READ ONLY;
    SELECT coalesce(json_agg(row_to_json(m) ORDER BY m.name), '[]'::json)
    FROM (
      SELECT i.name, i.latest_version AS version, i.state,
        ARRAY(SELECT d.name FROM ir_module_module_dependency d WHERE d.module_id = i.id ORDER BY d.name) AS db_dependencies
      FROM ir_module_module i
      WHERE i.state IN ('installed','to upgrade','to remove','to install')
    ) m;
    COMMIT;
  ")" || die "Could not read module metadata."
  # Same image, paths and effective UID as serve; network disabled and data RO.
  printf '%s\n' "$metadata" | pod run --rm -i --pull=never \
    --network=none --image-volume=ignore \
    --userns="keep-id:uid=$uid,gid=$gid" --user="$uid:$gid" \
    --cap-drop=all --security-opt=no-new-privileges --read-only \
    -v "$data:/var/lib/odoo:ro" \
    -v "$root/config/odoo.conf:/etc/odoo/odoo.conf:ro" \
    -v "$DEVENV_STATE/qz-certs:/etc/odoo/qz_certs:ro" \
    -v "$root/scripts/audit-odoo-modules.py:/tmp/audit-odoo-modules.py:ro" \
    "${mounts[@]}" --entrypoint=/usr/bin/python3 "$image" /tmp/audit-odoo-modules.py
}
approve_db() {
  [[ -f "$review" ]] || die "No ZIP restore review pending."
  check_db
  no_pending
  stopped
  require_odoo
  audit_db || die "Module audit failed; approval marker retained."
  printf 'Confirm custom integrations and sensitive data were reviewed/neutralized. Type APPROVE: '
  read -r confirm
  [[ "$confirm" == APPROVE ]] || die "Cancelled."
  rm -- "$review"
}
restore_db() {
  if [[ $# -ge 1 && "$1" == *.[zZ][iI][pP] ]]; then restore_zip "$@"; return; fi
  [[ $# -ge 1 && $# -le 2 && -f "$1" ]] || die "Usage: odoo-db-restore sanitized.dump [sanitized-filestore-dir]"
  no_pending
  [[ "$(db_kind)" == empty ]] || die "Restore only to an empty lab database. No existing database is overwritten."
  [[ ! -e "$data/filestore/$db" ]] || die "Target filestore already exists."
  [[ $# == 1 || -d "$2" ]] || die "Filestore source must be a directory."
  pg_restore --list "$1" >/dev/null || die "Expected a trusted PostgreSQL custom-format dump."
  printf 'Restore sanitized dump into %s:%s/%s. Type RESTORE: ' 127.0.0.1 "$port" "$db"
  read -r confirm
  [[ "$confirm" == RESTORE ]] || die "Cancelled."
  printf 'Incomplete restore of %s\n' "$db" > "$pending"
  PGPASSWORD="$password" pg_restore --no-owner --no-privileges --exit-on-error --single-transaction \
    -h 127.0.0.1 -p "$port" -U "$role" -d "$db" "$1"
  require_odoo
  if [[ $# == 2 ]]; then
    mkdir -p "$data/filestore/$db"
    cp -a --no-preserve=ownership "$2/." "$data/filestore/$db/"
  fi
  rm -- "$pending"
  printf 'Restore complete. Verify sanitization and addon dependencies before starting Odoo.\n'
}

action="${1:-}"
[[ $# -gt 0 ]] || die "Missing action."
shift
case "$action" in
  configure) configure "$@" ;;
  db-ready) db_ready ;;
  db-status)
    check_db
    printf 'Database: %s (%s)\n' "$db" "$(db_kind)"
    [[ ! -e "$pending" ]] || cat "$pending"
    [[ ! -e "$review" ]] || cat "$review"
    ;;
  doctor)
    prepare
    printf 'Image: %s\nImage UID:GID: %s:%s\nContainer: %s\nState: %s\n' "$image" "$uid" "$gid" "$name" "$data"
    pod run --rm --pull=never --image-volume=ignore --network=none --entrypoint=/usr/bin/python3 "$image" -c 'import odoo, pyafipws, M2Crypto; print("Odoo and AFIP imports OK")'
    if db_ready; then printf 'PostgreSQL: ready (%s)\n' "$(db_kind)"; else printf 'PostgreSQL: not ready (start postgres)\n'; fi
    ;;
  audit) audit_db ;;
  approve) approve_db ;;
  serve|init|install|update|test|shell|restore)
    check_db
    prepare
    stopped
    no_pending
    if [[ "$action" != restore && -e "$review" ]]; then die "Restored data requires review; run odoo-db-approve after neutralizing custom integrations."; fi
    case "$action" in
      serve)
        check_http_port
        init_db
        # exec keeps Podman as the supervised process; SIGTERM is proxied to Odoo.
        exec podman --remote=false run "${opts[@]}" --entrypoint=/usr/bin/odoo "$image" --config=/etc/odoo/odoo.conf --dev=all
        ;;
      init) init_db ;;
      install) check_module "$@"; require_odoo; run_odoo -i "$1" --no-http --stop-after-init ;;
      update) check_module "$@"; require_odoo; run_odoo -u "$1" --no-http --stop-after-init ;;
      test) check_module "$@"; require_odoo; run_odoo -i "$1" -u "$1" --test-enable --test-tags="/$1" --no-http --stop-after-init ;;
      shell)
        require_odoo
        exec podman --remote=false run -it "${opts[@]}" --entrypoint=/usr/bin/odoo "$image" shell --config=/etc/odoo/odoo.conf --no-http
        ;;
      restore) restore_db "$@" ;;
    esac
    ;;
  *) die "Unknown action: $action" ;;
esac
