#!/usr/bin/env python3
"""Read-only preflight: compare restored DB metadata with effective Odoo addons."""
import configparser
import json
import os
import re
import sys
from collections import defaultdict, deque
from pathlib import Path

REQUIRED_STATES = {"installed", "to upgrade", "to remove", "to install"}
MODULE_NAME = re.compile(r"[A-Za-z0-9_]+")


def audit(rows, configured, effective, resolve, manifest, external, emit=print):
    errors, warnings = [], []

    def error(message):
        errors.append(message)
        emit("FAIL " + message)

    def warn(message):
        warnings.append(message)
        emit("WARN " + message)

    def passed(message):
        emit("PASS " + message)

    # Odoo may add built-in paths; inspect both explicitly configured and actual
    # search paths. Preserve precedence, but don't count the same real dir twice.
    paths = list(dict.fromkeys(str(Path(p).resolve()) for p in effective))
    if not configured:
        error("No configured addons_path")
    for p in dict.fromkeys(configured + list(effective)):
        if not os.path.isdir(p) or not os.access(p, os.R_OK | os.X_OK):
            error(f"Addon path missing or inaccessible: {p}")
        else:
            passed(f"Addon path readable: {p}")
    for p in configured:
        if str(Path(p).resolve()) not in paths:
            error(f"Configured addon path not active in Odoo: {p}")

    candidates = defaultdict(set)
    for path in paths:
        try:
            for child in Path(path).iterdir():
                if child.is_dir() and any((child / n).is_file() for n in ("__manifest__.py", "__openerp__.py")):
                    candidates[child.name].add(str(child.resolve()))
                elif child.suffix == ".zip" and child.is_file():
                    candidates[child.stem].add(str(child.resolve()))
        except OSError as exc:
            error(f"Cannot enumerate {path}: {exc}")

    records = {row["name"]: row for row in rows if row["state"] in REQUIRED_STATES}
    if "base" not in records:
        error("Restored database has no active base module")
    emit(f"INFO {len(records)} active/pending DB modules; {len(candidates)} discovered addon names")
    queue = deque(sorted(records))
    seen = set()
    resolved_count = 0
    while queue:
        name = queue.popleft()
        if name in seen:
            continue
        seen.add(name)
        if not isinstance(name, str) or not MODULE_NAME.fullmatch(name):
            error(f"Invalid module technical name: {name!r}")
            continue
        row = records.get(name)
        if row and row["state"] != "installed":
            warn(f"{name}: pending database state {row['state']!r}")
        try:
            path = resolve(name)
            if not path:
                error(f"Missing module: {name}")
                continue
            if len(candidates[name]) > 1:
                error(f"Duplicate required module {name}: {', '.join(sorted(candidates[name]))}; Odoo selects {path}")
            info = manifest(name, path)
            if not info:
                error(f"Missing/unreadable manifest: {name} ({path})")
                continue
            # A module with installable=False is not loadable as a normal addon.
            if not info.get("installable", True):
                error(f"Required module is not installable: {name}")
            resolved_count += 1
            local_version = info.get("version")
            if row and row.get("version") and local_version != row["version"]:
                warn(f"{name}: DB version {row['version']} != local manifest {local_version} ({path})")
            try:
                external(info)
            except Exception as exc:
                error(f"{name}: external dependency check failed: {exc}")
            deps = info.get("depends", [])
            if not isinstance(deps, (list, tuple)) or any(not isinstance(d, str) for d in deps):
                error(f"{name}: invalid manifest dependency list")
                continue
            for dep in deps:
                if dep not in records:
                    error(f"{name}: required dependency {dep} not installed/pending in database")
                queue.append(dep)
            for dep in (row or {}).get("db_dependencies", []):
                if dep not in deps:
                    warn(f"{name}: recorded DB dependency {dep} absent from local manifest")
                if dep not in records:
                    error(f"{name}: recorded DB dependency {dep} not installed/pending")
                queue.append(dep)
        except Exception as exc:
            error(f"{name}: cannot inspect module: {type(exc).__name__}: {exc}")

    for name, locations in sorted(candidates.items()):
        if name not in seen and len(locations) > 1:
            warn(f"Duplicate unused module {name}: {', '.join(sorted(locations))}")

    emit(f"SUMMARY required={len(seen)} resolved={resolved_count} errors={len(errors)} warnings={len(warnings)}")
    if errors:
        emit("FAIL Module audit blocked. Resolve errors before approval.")
    else:
        emit("PASS Module audit passed; manual custom integration/data review still required.")
    return 1 if errors else 0


def main():
    # Only DB module metadata is sent via stdin. No database connection inside
    # the offline container; no registry loading or addon installation.
    rows = json.load(sys.stdin)
    if not isinstance(rows, list):
        raise ValueError("Expected a JSON array of database module records")
    conf = "/etc/odoo/odoo.conf"
    parser = configparser.ConfigParser(interpolation=None)
    with open(conf) as stream:
        parser.read_file(stream)
    configured = [p.strip() for p in parser["options"]["addons_path"].split(",") if p.strip()]
    import odoo
    import odoo.addons
    from odoo.modules import module
    odoo.tools.config.parse_config(["--config=" + conf])
    module.initialize_sys_path()
    return audit(
        rows, configured, list(odoo.addons.__path__),
        lambda name: module.get_module_path(name, display_warning=False),
        lambda name, path: module.get_manifest(name, path),
        module.check_manifest_dependencies,
    )


if __name__ == "__main__":
    sys.exit(main())
