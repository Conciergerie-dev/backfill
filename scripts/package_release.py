#!/usr/bin/env python3

# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

"""Create the immutable public release contract using only reviewed source files."""

import argparse
import gzip
import hashlib
import io
import json
from pathlib import Path
import tarfile

import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "ops"))
from release_contract import validate_manifest, version_key  # noqa: E402

OPS_FILES = (
    ".env.example", "Caddyfile", "README.md", "backfill", "backfill.py",
    "docker-compose.prod.yml", "preflight.sh", "recovery", "release_contract.py", "upgrade_snapshot.exs", "demo.exs",
)
EXECUTABLES = {"backfill", "backfill.py", "preflight.sh", "recovery"}


def allows_empty_upgrade_origin(version):
    # 0.2.0 is the first numbered public release. Later numbered releases need an origin.
    return version == "0.2.0" or version.partition("-")[2].split(".", 1)[0] == "alpha"


def write_once(path, data):
    if path.exists():
        if path.read_bytes() != data:
            raise ValueError(f"Refusing to replace different release bytes: {path}")
    else:
        with path.open("xb") as output:
            output.write(data)


def package(root, output, image, release_digest, git_revision, upgrade_from=None, allow_local=False):
    root, output = Path(root), Path(output)
    version = (root / "VERSION").read_text().strip()
    version_key(version)
    files = {name: root / "ops" / name for name in OPS_FILES}
    files["VERSION"] = root / "VERSION"
    files["upgrade.ex"] = root / "apps/backfill_core/lib/backfill/release/upgrade.ex"
    archive = io.BytesIO()
    # Normalize timestamps, owners, order, and modes so a retry produces identical bytes.
    with gzip.GzipFile(fileobj=archive, mode="wb", filename="", mtime=0) as zipped:
        with tarfile.open(fileobj=zipped, mode="w", format=tarfile.USTAR_FORMAT) as bundle:
            for name, path in sorted(files.items()):
                if path.is_symlink() or not path.is_file():
                    raise ValueError(f"Missing or unsafe release file: {path}")
                content = path.read_bytes()
                entry = tarfile.TarInfo(name)
                entry.size = len(content)
                entry.mode = 0o755 if name in EXECUTABLES else 0o644
                bundle.addfile(entry, io.BytesIO(content))
    payload = archive.getvalue()
    origins = []
    if upgrade_from:
        source = validate_manifest(json.loads(Path(upgrade_from).read_text()), allow_local=allow_local)
        origins.append({key: source[key] for key in ("version", "image", "release_digest")})
    manifest = validate_manifest({
        "format_version": 1, "version": version, "git_revision": git_revision,
        "image": image, "release_digest": release_digest,
        "ops_sha256": hashlib.sha256(payload).hexdigest(),
        "platforms": ["linux/amd64"], "upgrade_from": origins,
    }, allow_local=allow_local)
    encoded = (json.dumps(manifest, indent=2, sort_keys=True) + "\n").encode()
    output.mkdir(parents=True, exist_ok=True)
    # Refuse all conflicting bytes before writing either part of an existing release.
    for name, data in (("backfill-ops.tar.gz", payload), ("release.json", encoded)):
        if (output / name).exists() and (output / name).read_bytes() != data:
            raise ValueError(f"Refusing to replace different release bytes: {output / name}")
    write_once(output / "backfill-ops.tar.gz", payload)
    write_once(output / "release.json", encoded)
    return manifest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--image", required=True)
    parser.add_argument("--release-digest", required=True)
    parser.add_argument("--git-revision", required=True)
    parser.add_argument("--upgrade-from", type=Path)
    parser.add_argument("--allow-local", action="store_true", help="Allow local registry images for qualification fixtures")
    args = parser.parse_args()
    try:
        manifest = package(**vars(args))
        print(f"Packaged Backfill {manifest['version']}: {args.output}")
    except (ValueError, KeyError, OSError) as error:
        parser.exit(1, f"Release packaging failed: {error}\n")


if __name__ == "__main__":
    main()
