#!/usr/bin/env python3

# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

"""Release workflow stages, bound to one commit and immutable artifact bytes.

Only the opt-in GitHub workflow invokes this script. It does not install software
or use operator credentials. Missing artifacts can be attached to drafts; existing
artifacts and image tags are compared and never overwritten.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import urllib.parse
import urllib.request

from package_release import allows_empty_upgrade_origin, package, validate_manifest, version_key, write_once

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ("release.json", "backfill-ops.tar.gz")


def run(*args, capture=True, env=None):
    result = subprocess.run(args, cwd=ROOT, check=True, text=True, env=env,
                            stdout=subprocess.PIPE if capture else None)
    return result.stdout.strip() if capture else None


def github(repository, endpoint, missing_ok=False):
    result = subprocess.run(["gh", "api", f"repos/{repository}/{endpoint}"],
                            text=True, capture_output=True, check=False)
    if result.returncode:
        if missing_ok and "HTTP 404" in result.stderr:
            return None
        raise ValueError(f"GitHub request failed: {endpoint}: {result.stderr.strip()}")
    return json.loads(result.stdout)


def release_by_tag(repository, tag, missing_ok=False):
    release = github(repository, f"releases/tags/{tag}", missing_ok=True)
    if release is not None:
        return release

    # A draft's pending tag can be found through GraphQL before the Git ref exists.
    owner, name = repository.split("/", 1)
    query = """query($owner: String!, $name: String!, $tag: String!) {
      repository(owner: $owner, name: $name) {
        release(tagName: $tag) { databaseId }
      }
    }"""
    response = run("gh", "api", "graphql", "-f", f"query={query}", "-f", f"owner={owner}",
                   "-f", f"name={name}", "-f", f"tag={tag}")
    repo = json.loads(response)["data"]["repository"]
    if repo is None:
        raise ValueError(f"Cannot access GitHub repository {repository}")
    pending = repo["release"]
    if pending is None:
        if missing_ok:
            return None
        raise ValueError(f"GitHub release {tag} was not found in {repository}")
    release = github(repository, f"releases/{pending['databaseId']}")
    if release["tag_name"] != tag:
        raise ValueError(f"Release tag changed during lookup of {tag}")
    return release


def download(url, path):
    if urllib.parse.urlsplit(url).scheme != "https":
        raise ValueError("Release assets must be downloaded over HTTPS")
    with urllib.request.urlopen(url, timeout=120) as response:
        if urllib.parse.urlsplit(response.url).scheme != "https":
            raise ValueError("Release download redirected away from HTTPS")
        write_once(path, response.read())


def verify_bundle(directory):
    manifest = validate_manifest(json.loads((directory / "release.json").read_text()))
    archive = directory / "backfill-ops.tar.gz"
    if hashlib.sha256(archive.read_bytes()).hexdigest() != manifest["ops_sha256"]:
        raise ValueError(f"Operations archive checksum mismatch: {directory}")
    return manifest


def fetch_release(repository, release, directory, allow_partial=False):
    directory.mkdir(parents=True, exist_ok=True)
    names = {asset["name"] for asset in release["assets"]}
    if not allow_partial and not set(ASSETS).issubset(names):
        raise ValueError(f"Release {release['tag_name']} has incomplete assets")
    for name in ASSETS:
        if name in names:
            run("gh", "release", "download", release["tag_name"], "--repo", repository,
                "--pattern", name, "--dir", str(directory), capture=False)
    if set(ASSETS).issubset(names):
        return verify_bundle(directory)
    if (directory / "release.json").exists():
        return validate_manifest(json.loads((directory / "release.json").read_text()))
    return None


def origin_identity(manifest):
    return {key: manifest[key] for key in ("version", "image", "release_digest")}


def resolve(repository, output):
    version = (ROOT / "VERSION").read_text().strip()
    version_key(version)
    revision = run("git", "rev-parse", "HEAD")
    run("git", "merge-base", "--is-ancestor", revision, "origin/main")
    previous_version = subprocess.run(["git", "show", "HEAD^:VERSION"], cwd=ROOT,
                                      text=True, capture_output=True, check=False)
    if previous_version.returncode == 0 and previous_version.stdout.strip() == version:
        raise ValueError("This commit does not change VERSION; select the original release commit")
    notes = ROOT / "docs" / "releases" / f"{version}.md"
    if not notes.exists() or "<!--" in notes.read_text() or "TODO" in notes.read_text():
        raise ValueError(f"Review and complete release notes before publishing: {notes}")
    output.mkdir(parents=True, exist_ok=True)
    existing = release_by_tag(repository, f"v{version}", missing_ok=True)
    candidate = None
    if existing:
        # Stable candidates are temporarily prereleases until anonymous downloads
        # pass. A retry must accept this intermediate publication state.
        if "-" in version and not existing["prerelease"]:
            raise ValueError("Release prerelease flag disagrees with its version")
        candidate = fetch_release(repository, existing, output / "existing", allow_partial=True)
        if candidate and candidate["git_revision"] != revision:
            raise ValueError("This version is already bound to a different commit")
        if not candidate and (not existing["draft"] or existing["target_commitish"] != revision):
            raise ValueError("Cannot resume a release without a matching immutable commit")
    source = resolve_upgrade_source(repository, output, version, candidate)
    source_revision = source["git_revision"] if source else None
    # Fresh-install releases use the same first-parent diff as CI on the release PR.
    check_base = source_revision or run("git", "rev-parse", "HEAD^1")
    run("git", "cat-file", "-e", f"{check_base}^{{commit}}")
    state = {"repository": repository, "version": version, "revision": revision,
             "source_revision": source_revision, "check_base": check_base}
    write_once(output / "pipeline.json", (json.dumps(state, indent=2) + "\n").encode())
    support = f"upgrade from {source['version']}" if source else "fresh installs only"
    print(f"Resolved Backfill {version} at {revision} ({support})")


def resolve_upgrade_source(repository, output, version, candidate):
    expected_origin = None
    if candidate:
        if not candidate["upgrade_from"]:
            if allows_empty_upgrade_origin(version):
                # Preserve the staged manifest even if a stable release now exists.
                return None
            raise ValueError(f"Release {version} requires an upgrade origin in its staged manifest")
        expected_origin = candidate["upgrade_from"][0]
        source_release = github(repository, f"releases/tags/v{expected_origin['version']}", missing_ok=True)
        # An approved baseline can point to a published alpha. On retry verify
        # it against the same committed baseline used to stage the candidate.
        if source_release and source_release["prerelease"]:
            source_release = None
    else:
        source_release = github(repository, "releases/latest", missing_ok=True)
    if source_release:
        if source_release["draft"] or source_release["prerelease"]:
            raise ValueError("The routine upgrade origin must be a published stable release")
        source = fetch_release(repository, source_release, output / "source")
        if source_release["tag_name"] != f"v{source['version']}":
            raise ValueError("Source tag and manifest version disagree")
    else:
        baseline_path = ROOT / ".github" / "release-baseline.json"
        if not baseline_path.exists():
            if expected_origin is None and allows_empty_upgrade_origin(version):
                return None
            raise ValueError("Upgrade qualification needs a stable release or owner-approved .github/release-baseline.json")
        baseline = json.loads(baseline_path.read_text())
        source = validate_manifest(baseline["release"])
        source_dir = output / "source"
        source_dir.mkdir(parents=True)
        write_once(source_dir / "release.json", (json.dumps(source, indent=2, sort_keys=True) + "\n").encode())
        download(baseline["ops_url"], source_dir / "backfill-ops.tar.gz")
        verify_bundle(source_dir)
    if expected_origin and origin_identity(source) != expected_origin:
        raise ValueError("The candidate's original upgrade source has changed")
    if version_key(source["version"]) >= version_key(version):
        raise ValueError("The release must be newer than the qualified source release")
    return source


def image_digest(reference):
    result = subprocess.run(["docker", "buildx", "imagetools", "inspect", reference,
                             "--format", "{{.Manifest.Digest}}"],
                            text=True, capture_output=True, check=False)
    if result.returncode:
        if re.search(r"(?:manifest unknown|not found)", result.stderr, re.IGNORECASE):
            return None
        raise ValueError(f"Cannot inspect image {reference}: {result.stderr.strip()}")
    digest = result.stdout.strip()
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
        raise ValueError(f"Unexpected OCI digest for {reference}")
    return digest


def check_image(image, version, revision):
    run("docker", "pull", image, capture=False)
    details = json.loads(run("docker", "image", "inspect", image))[0]
    labels = details["Config"].get("Labels") or {}
    if (labels.get("org.opencontainers.image.version") != version
            or labels.get("org.opencontainers.image.revision") != revision
            or details["Os"] != "linux" or details["Architecture"] != "amd64"):
        raise ValueError("Image labels/platform do not match the tested release commit")
    content_version = run("docker", "run", "--rm", "--network", "none", "--entrypoint", "cat",
                          image, "/app/VERSION")
    if content_version != version:
        raise ValueError("The packaged application VERSION differs from its image label")
    release_version = run("docker", "run", "--rm", "--network", "none", "--entrypoint", "cat",
                          image, "/app/releases/start_erl.data").split()
    if len(release_version) != 2 or release_version[1] != version:
        raise ValueError("The compiled OTP release version differs from the release manifest")
    return run("docker", "run", "--rm", "--network", "none", "--entrypoint", "cat", image,
               "/app/release.sha256")


def compare_remote_assets(repository, release, candidate, permit_missing=False):
    names = {asset["name"] for asset in release["assets"]}
    with tempfile.TemporaryDirectory() as temporary:
        directory = Path(temporary)
        for name in ASSETS:
            if name not in names:
                if permit_missing:
                    continue
                raise ValueError(f"Release asset missing: {name}")
            run("gh", "release", "download", release["tag_name"], "--repo", repository,
                "--pattern", name, "--dir", str(directory), capture=False)
            if (directory / name).read_bytes() != (candidate / name).read_bytes():
                raise ValueError(f"Refusing to overwrite different release asset bytes: {name}")
    return names


def stage(output, state):
    repository, version, revision = (state[key] for key in ("repository", "version", "revision"))
    image_name = f"ghcr.io/{repository.lower()}"
    candidate_tag = f"{image_name}:candidate-{revision}"
    retained = output / "existing/release.json"
    if retained.exists():
        # A draft already binds this version to these bytes, even if its convenience
        # candidate tag was deleted. Never rebuild a retained release on retry.
        image = validate_manifest(json.loads(retained.read_text()))["image"]
    else:
        digest = image_digest(candidate_tag)
        if digest is None:
            run("docker", "buildx", "build", "--platform", "linux/amd64", "--push",
                "--build-arg", f"VERSION={version}", "--build-arg", f"GIT_REVISION={revision}",
                "--tag", candidate_tag, ".", capture=False)
            digest = image_digest(candidate_tag)
        if digest is None:
            raise ValueError("Candidate image was not retained in GHCR")
        image = f"{image_name}@{digest}"
    release_digest = check_image(image, version, revision)
    candidate_dir = output / "candidate"
    origin = output / "source/release.json" if state["source_revision"] is not None else None
    package(ROOT, candidate_dir, image, release_digest, revision, origin)
    tag = f"v{version}"
    existing = release_by_tag(repository, tag, missing_ok=True)
    if not existing:
        args = ["gh", "release", "create", tag, "--repo", repository, "--target", revision,
                "--draft", "--latest=false", "--title", f"Backfill {version}",
                "--notes-file", str(ROOT / "docs/releases" / f"{version}.md")]
        if "-" in version:
            args.append("--prerelease")
        run(*args, capture=False)
        existing = release_by_tag(repository, tag)
    names = compare_remote_assets(repository, existing, candidate_dir, permit_missing=existing["draft"])
    if existing["draft"] and "release.json" not in names and existing["target_commitish"] != revision:
        raise ValueError("Cannot stage assets on a draft targeting a different commit")
    for name in ASSETS:
        if name not in names:
            run("gh", "release", "upload", tag, "--repo", repository,
                str(candidate_dir / name), capture=False)
    print(f"Staged immutable candidate: {image}")


def ensure_tag(repository, tag, revision):
    reference = github(repository, f"git/ref/tags/{tag}", missing_ok=True)
    if reference:
        obj = reference["object"]
        while obj["type"] == "tag":
            obj = github(repository, f"git/tags/{obj['sha']}")["object"]
        if obj["type"] != "commit" or obj["sha"] != revision:
            raise ValueError(f"Refusing to move existing release tag {tag}")
    else:
        run("gh", "api", f"repos/{repository}/git/refs", "--method", "POST",
            "-f", f"ref=refs/tags/{tag}", "-f", f"sha={revision}", capture=False)


def publish(output, state):
    repository, version, revision = (state[key] for key in ("repository", "version", "revision"))
    candidate = output / "candidate"
    manifest = verify_bundle(candidate)
    if manifest["git_revision"] != revision or manifest["version"] != version:
        raise ValueError("Candidate identity changed after qualification")
    tag = f"v{version}"
    release = release_by_tag(repository, tag)
    compare_remote_assets(repository, release, candidate)
    image = manifest["image"]
    if check_image(image, version, revision) != manifest["release_digest"]:
        raise ValueError("Candidate release-content digest changed")
    ensure_tag(repository, tag, revision)
    version_image = f"ghcr.io/{repository.lower()}:{tag}"
    existing_digest = image_digest(version_image)
    wanted_digest = image.split("@", 1)[1]
    if existing_digest and existing_digest != wanted_digest:
        raise ValueError("Refusing to replace a different image at the release version tag")
    if existing_digest is None:
        # Preserve a single manifest as well as an existing multi-manifest index byte-for-byte.
        run("docker", "buildx", "imagetools", "create", "--prefer-index=false",
            "--tag", version_image, image, capture=False)
    if image_digest(version_image) != wanted_digest:
        raise ValueError("Promoted image bytes differ from the qualified candidate")
    # Empty Docker config proves operators can pull without a GitHub account.
    with tempfile.TemporaryDirectory() as docker_config:
        run("docker", "--config", docker_config, "pull", image, capture=False)
    if release["draft"]:
        # A temporary prerelease cannot become the default, including when the
        # repository has no stable release yet. Immutable release metadata can
        # change later; the assets and Git tag remain locked.
        run("gh", "release", "edit", tag, "--repo", repository,
            "--draft=false", "--prerelease=true", "--latest=false", capture=False)
    # Public downloads must work before exposing a stable/default upgrade target.
    with tempfile.TemporaryDirectory() as temporary:
        directory = Path(temporary)
        for name in ASSETS:
            download(f"https://github.com/{repository}/releases/download/{tag}/{name}", directory / name)
            if (directory / name).read_bytes() != (candidate / name).read_bytes():
                raise ValueError(f"Public release asset differs from the tested candidate: {name}")
    if "-" not in version:
        latest = github(repository, "releases/latest", missing_ok=True)
        promote = latest is None or version_key(latest["tag_name"].removeprefix("v")) < version_key(version)
        if release["draft"] or release["prerelease"]:
            run("gh", "release", "edit", tag, "--repo", repository,
                "--prerelease=false", "--latest" if promote else "--latest=false", capture=False)
        elif promote:
            run("gh", "release", "edit", tag, "--repo", repository, "--latest", capture=False)
    print(f"Published Backfill {version}: https://github.com/{repository}/releases/tag/{tag}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stage", choices=("resolve", "stage", "publish"))
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--repository", default=os.environ.get("GITHUB_REPOSITORY", "backfill-io/backfill"))
    args = parser.parse_args()
    try:
        if os.environ.get("BACKFILL_RELEASES_ENABLED") != "true":
            raise ValueError("Publication is disabled; the owner must opt in after release qualification")
        if args.repository != "backfill-io/backfill":
            raise ValueError("This publication workflow is restricted to the canonical repository")
        if args.stage == "resolve":
            resolve(args.repository, args.output.resolve())
        else:
            state = json.loads((args.output / "pipeline.json").read_text())
            if state["repository"] != args.repository or state["revision"] != run("git", "rev-parse", "HEAD"):
                raise ValueError("Release checkout differs from its resolved commit")
            {"stage": stage, "publish": publish}[args.stage](args.output.resolve(), state)
    except (ValueError, OSError, KeyError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Release publication stopped: {error}\nRetry the same commit; do not replace published bytes.\n")


if __name__ == "__main__":
    main()
