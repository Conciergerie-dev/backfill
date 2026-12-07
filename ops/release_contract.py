# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

"""The shared immutable release contract used by packaging and the operator CLI."""

import re

VERSION_PATTERN = re.compile(
    r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)"
    r"(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?"
)
DIGEST_PATTERN = re.compile(r"sha256:[0-9a-f]{64}")
IMAGE_PATTERN = re.compile(r"ghcr\.io/backfill-io/backfill@sha256:[0-9a-f]{64}")
LOCAL_IMAGE_PATTERN = re.compile(r"[a-z0-9][a-z0-9.:/_-]*@sha256:[0-9a-f]{64}")


def version_key(version):
    """Compare SemVer core/prerelease identifiers without accepting mutable aliases."""
    match = VERSION_PATTERN.fullmatch(version) if isinstance(version, str) else None
    if not match:
        raise ValueError(f"Invalid version: {version!r}; use 0.2.0 or 0.2.0-rc.1")
    major, minor, patch, prerelease = match.groups()
    identifiers = []
    for part in (prerelease or "").split("."):
        if part.isdigit():
            if len(part) > 1 and part.startswith("0"):
                raise ValueError("Numeric prerelease identifiers cannot have leading zeros")
            identifiers.append((0, int(part)))
        else:
            identifiers.append((1, part))
    return (int(major), int(minor), int(patch), prerelease is None, tuple(identifiers))


def validate_manifest(manifest, allow_local=False):
    image_pattern = LOCAL_IMAGE_PATTERN if allow_local else IMAGE_PATTERN
    if not isinstance(manifest, dict) or type(manifest.get("format_version")) is not int or manifest["format_version"] != 1:
        raise ValueError("Unsupported release manifest format")
    for field in ("version", "git_revision", "image", "release_digest", "ops_sha256"):
        if not isinstance(manifest.get(field), str):
            raise ValueError(f"Release manifest is missing a valid {field}")
    version_key(manifest["version"])
    if not re.fullmatch(r"[0-9a-f]{40}", manifest["git_revision"]):
        raise ValueError("A release must name its exact Git revision")
    if not image_pattern.fullmatch(manifest["image"]):
        raise ValueError("A release image must use an immutable GHCR SHA-256 digest")
    if not DIGEST_PATTERN.fullmatch(manifest["release_digest"]):
        raise ValueError("Invalid release-content digest")
    if not re.fullmatch(r"[0-9a-f]{64}", manifest["ops_sha256"]):
        raise ValueError("Invalid operations archive checksum")
    if manifest.get("platforms") != ["linux/amd64"]:
        raise ValueError("Only the qualified linux/amd64 platform is supported")
    origins = manifest.get("upgrade_from")
    if not isinstance(origins, list) or len(origins) > 1:
        raise ValueError("The release supports at most one qualified upgrade origin")
    for origin in origins:
        if not isinstance(origin, dict) or any(not isinstance(origin.get(key), str) for key in ("version", "image", "release_digest")):
            raise ValueError("Upgrade origin is missing its exact identity")
        if version_key(origin["version"]) >= version_key(manifest["version"]):
            raise ValueError("Upgrade origin must be older than the release")
        if not image_pattern.fullmatch(origin["image"]):
            raise ValueError("Upgrade origin must name an immutable GHCR image")
        if not DIGEST_PATTERN.fullmatch(origin["release_digest"]):
            raise ValueError("Upgrade origin needs an exact release-content digest")
    return manifest
