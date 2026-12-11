#!/usr/bin/env python3
"""Extract only Odoo's SQL and filestore from a trusted database-manager ZIP."""
import json
import re
import shutil
import stat
import sys
import zipfile
from pathlib import Path, PurePosixPath

source, dest = map(Path, sys.argv[1:])
with zipfile.ZipFile(source) as archive:
    entries = archive.infolist()
    names = [entry.filename for entry in entries]
    if len(names) != len(set(names)):
        raise ValueError("Duplicate ZIP member")
    if "dump.sql" not in names or "manifest.json" not in names:
        raise ValueError("Expected an Odoo database-manager ZIP (dump.sql and manifest.json)")
    manifest_info = archive.getinfo("manifest.json")
    if manifest_info.file_size > 1024 * 1024:
        raise ValueError("Unexpected manifest size")
    manifest = json.loads(archive.read(manifest_info))
    version = manifest.get("version", "")
    if not isinstance(version, str) or not re.fullmatch(r"18\.\d+(?:[.\-+~_][A-Za-z0-9]+)*", version):
        raise ValueError(f"Expected Odoo 18.x, got {version!r}")
    selected = []
    for entry in entries:
        name = entry.filename
        if name != "dump.sql" and not name.startswith("filestore/"):
            continue
        parts = PurePosixPath(name).parts
        if (name.startswith("/") or "\\" in name or any(p in (".", "..", "") for p in name.rstrip("/").split("/"))
                or stat.S_ISLNK(entry.external_attr >> 16)):
            raise ValueError(f"Unsafe ZIP member: {name!r}")
        if name == "dump.sql" and (entry.is_dir() or entry.file_size == 0):
            raise ValueError("Missing SQL payload")
        selected.append((entry, parts))
    required = sum(entry.file_size for entry, _ in selected)
    if shutil.disk_usage(dest).free < required:
        raise ValueError("Insufficient disk space for ZIP extraction (database needs additional space)")
    for entry, parts in selected:
        target = dest.joinpath(*parts)
        if entry.is_dir():
            target.mkdir(parents=True, exist_ok=True)
        else:
            target.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(entry) as reader, target.open("xb") as writer:
                shutil.copyfileobj(reader, writer)
    print(f"Odoo {version}: SQL and filestore extracted.")
