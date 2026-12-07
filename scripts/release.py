#!/usr/bin/env python3

# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

"""Prepare a reviewed release PR; publication is handled by the gated workflow."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile

from package_release import allows_empty_upgrade_origin, version_key

ROOT = Path(__file__).resolve().parents[1]


def run(*args, capture=True):
    result = subprocess.run(args, cwd=ROOT, check=True, text=True,
                            stdout=subprocess.PIPE if capture else None)
    return result.stdout.strip() if capture else None


def prepare(version):
    current = (ROOT / "VERSION").read_text().strip()
    if version_key(version) <= version_key(current):
        raise ValueError(f"The release version must be newer than {current}")
    if run("git", "status", "--porcelain"):
        raise ValueError("Commit or stash local changes before preparing a release")
    run("gh", "auth", "status", capture=False)
    run("git", "fetch", "origin", "main", "--tags", capture=False)
    if run("git", "rev-parse", "HEAD") != run("git", "rev-parse", "origin/main"):
        raise ValueError("Start from the latest origin/main commit")
    tag = f"v{version}"
    if run("git", "tag", "--list", tag):
        raise ValueError(f"Release tag {tag} already exists; published versions cannot be reused")
    repository = run("gh", "repo", "view", "--json", "nameWithOwner", "--jq", ".nameWithOwner")
    releases = json.loads(run("gh", "release", "list", "--repo", repository,
                             "--limit", "100", "--json", "tagName,isDraft,isPrerelease"))
    stable = [release["tagName"] for release in releases
              if not release["isDraft"] and not release["isPrerelease"]]
    if any(release["tagName"] == tag for release in releases):
        raise ValueError(f"Release {tag} already exists, including drafts")
    previous = max(stable, key=lambda tag: version_key(tag.removeprefix("v"))) if stable else None
    changes = run("git", "log", "--pretty=format:- %s (%h)",
                  f"{previous}..HEAD" if previous else "HEAD")
    branch = f"release/{version}"
    run("git", "switch", "-c", branch, capture=False)
    notes_path = ROOT / "docs" / "releases" / f"{version}.md"
    notes_path.parent.mkdir(parents=True, exist_ok=True)
    fresh_only = (not previous and not (ROOT / ".github/release-baseline.json").exists()
                  and allows_empty_upgrade_origin(version))
    if fresh_only:
        compatibility = "Fresh installs only. This release supports no in-place upgrades."
        recovery = "Use the installation's encrypted backup to restore a fresh install."
    else:
        compatibility = (
            f"<!-- Review before merge. Previous stable release: {previous or 'none; approved baseline required'}. -->\n"
            "The release manifest records the exact source release tested by CI."
        )
        recovery = (
            "Run `./backfill rollback` to restore the saved pre-upgrade checkpoint. "
            "After candidate startup, review provider activity before restarting."
        )
    notes_path.write_text(
        f"# Backfill {version}\n\n## Changes\n\n{changes}\n\n"
        f"## Upgrade compatibility\n\n{compatibility}\n\n"
        "## Configuration\n\n<!-- Describe required configuration changes, or write None. -->\n\n"
        f"## Recovery\n\n{recovery}\n"
    )
    (ROOT / "VERSION").write_text(version + "\n")
    # Run the required gates before committing the prepared version/notes change.
    run("mix", "backfill.check", "--base", "origin/main", capture=False)
    run("python3", "-m", "unittest", "discover", "-s", "scripts/tests", capture=False)
    run("python3", "-m", "unittest", "discover", "-s", "tests", capture=False)
    # These tests exercise schema/role maintenance. Never inherit the app role or
    # its database name from an ordinary development shell.
    test_environment = dict(os.environ, MIX_ENV="test", DB_NAME="backfill_test",
                            DB_USER=os.environ.get("MIGRATION_DB_USER", "postgres"),
                            DB_PASSWORD=os.environ.get("MIGRATION_DB_PASSWORD", "postgres"))
    subprocess.run(["mix", "test", "test/backfill/release/installation_test.exs",
                    "test/backfill/release/configuration_test.exs"],
                   cwd=ROOT / "apps/backfill_core", env=test_environment, check=True)
    run("git", "add", "VERSION", str(notes_path.relative_to(ROOT)), capture=False)
    run("git", "commit", "-m", f"chore: prepare Backfill {version}", "-m",
        "Update the shared application version and prepare release notes for review. "
        "Merging this release PR publishes only after the enabled release gates pass.", capture=False)
    run("git", "push", "-u", "origin", branch, capture=False)
    body = (
        f"Prepare Backfill {version}. Review the upgrade compatibility, configuration, "
        "and recovery sections in the release notes before merging.\n\n"
        "When release automation is enabled, merging publishes the exact tested commit "
        "after testing installation, public artifact access, and any supported upgrade and rollback.\n\n"
        "Validation: shared quality gate, release tooling tests, and focused installation/recovery tests.\n"
    )
    with tempfile.NamedTemporaryFile(mode="w", suffix=".md") as file:
        file.write(body)
        file.flush()
        run("gh", "pr", "create", "--repo", repository, "--base", "main", "--head", branch,
            "--title", f"chore: release Backfill {version}", "--body-file", file.name, capture=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version", help="New version, for example 0.2.0 or 0.2.0-rc.1")
    args = parser.parse_args()
    try:
        prepare(args.version)
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Release preparation stopped: {error}\nChanges are retained for review; nothing was published.\n")


if __name__ == "__main__":
    main()
