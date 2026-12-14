# Releasing Backfill

## Cut a versioned OSS release

Prepare a release from a clean checkout of the latest `origin/main`:

```sh
./scripts/release 0.2.0
```

The command requires Git, Python 3.11 or newer, an authenticated GitHub CLI, and
Backfill's normal development/test dependencies. It updates the shared `VERSION`,
creates release notes, runs the quality gate and focused tests, commits a release
branch, and opens a PR against `main`. It does not publish an image or release.

Focused installation tests use `backfill_test` and maintenance credentials because
those tests create roles and exercise migrations. The supported development
Compose database uses `postgres` / `postgres`; set `MIGRATION_DB_USER` and
`MIGRATION_DB_PASSWORD` for a different maintenance account. These overrides apply
only to the test subprocess; ordinary application commands retain their app role.

Review the notes in `docs/releases/0.2.0.md`. Replace the review comments with the
actual compatibility and configuration details before merging. An unresolved
comment or `TODO` prevents publication. Use `0.2.0-rc.1` for a prerelease; the
workflow never makes a prerelease the default operator upgrade target.

After publication is enabled, merging the version PR authorizes the workflow to
publish that exact merge commit when its gates pass. Ordinary merges without a
`VERSION` change do not publish. Connector packages keep their independent versions.

### Publish the first numbered release

Backfill is in beta. Its first public version is `0.2.0` and its Git tag is
`v0.2.0`. Prepare the version PR with `./scripts/release 0.2.0` from a clean
checkout of the latest `origin/main`. Review the release notes, enable publication,
and merge the version PR to start **Publish Backfill release**. The release
commit must have a parent with the previous value of `VERSION`.

When there is neither a published stable release nor an approved baseline, the workflow
packages `0.2.0` for fresh installations with `"upgrade_from": []`. It uses
the release commit's first parent as the comparison base and tests installation
and backup/restore with the staged archive, manifest, and image. After verifying
the image pull and both asset downloads anonymously, the workflow marks
`v0.2.0` as **Latest** on GitHub. Operators can download the two assets and
follow the [first installation instructions](../../ops/README.md#first-installation).

Maintainers can also request a fresh-install prerelease by choosing `alpha` as
its first prerelease identifier when no stable release or approved baseline
exists. Later numbered releases, release candidates and other prereleases
require an upgrade origin. Whenever a stable release or approved baseline is
available, the workflow tests upgrade and rollback from that origin, including
for `0.2.0` and alpha versions. A retry keeps the staged manifest's
`upgrade_from` value, including an empty list.

## Enable publication once

Publication is disabled unless the canonical repository has the Actions variable
`BACKFILL_RELEASES_ENABLED` set to `true`. Adding this implementation does not set
that variable, publish artifacts, change repository/package visibility, or approve
the first OSS release.

Before enabling it, complete the owner publication decision and required evidence
in the [release qualification guide](qualification.md).
The automated installation and recovery rehearsal covers synthetic books. Review
provider, product, and legal/history evidence separately.
A release that declares an upgrade origin also rehearses the upgrade and rollback using that release.

The repository must permit its workflow token to write releases and GHCR packages.
The approved image package must be publicly readable: the workflow deliberately
checks image pulls without registry credentials before publishing the release.
Approve the public repository and artifact list before changing their visibility.

### Approve an initial upgrade origin

For an upgrade-supporting release with no published stable predecessor, review and
commit `.github/release-baseline.json`. Once a stable release is published, the
workflow uses the latest stable release automatically. The one-time
baseline record has this structure:

```json
{
  "release": {
    "format_version": 1,
    "version": "0.1.0",
    "git_revision": "<exact 40-character approved source commit>",
    "image": "ghcr.io/backfill-io/backfill@sha256:<64-character OCI digest>",
    "release_digest": "sha256:<64-character release-content digest>",
    "ops_sha256": "<64-character operations archive SHA-256>",
    "platforms": ["linux/amd64"],
    "upgrade_from": []
  },
  "ops_url": "https://<approved artifact host>/backfill-ops.tar.gz"
}
```

The placeholder record above is documentation, not an approved baseline. The image,
source commit, release-content digest, archive, and qualification evidence must
refer to the actual supported installation. Its version must precede the proposed
release. The workflow verifies the archive hash. Keep the source commit available in the public history
as the base for the quality gate. Make the reviewed ops archive available
over HTTPS without credentials and retain its exact bytes for retries.

## What the workflow publishes

The upstream release workflow (removed from this fork, which publishes no release) runs serially and
binds every operation to one commit. It:

1. Resolves the supported upgrade origin, if any, and validates the version and notes.
2. Runs `mix backfill.check` against the resolved comparison base, release/CLI
   tests, and focused Elixir installation/recovery tests.
3. Builds the `linux/amd64` image once, or reuses the retained candidate on retry.
   It checks the OCI labels, packaged `VERSION`, compiled OTP release version, and
   release-content identity.
4. Creates the operations archive and manifest, and stages them on a draft release.
5. Rehearses a clean installation and backup/restore with the staged artifacts and
   synthetic books. Every candidate declaring an upgrade origin must also pass the
   upgrade from that exact origin and rollback.
6. Pins the Git tag and version image tag to the tested commit and bytes, verifies
   the draft assets and anonymous image pull, and publishes temporarily as a prerelease.
7. Downloads both release assets anonymously and checks their bytes before making
   the release stable and marking an eligible version latest. A first release stays
   out of stable discovery until that check passes; an older retry cannot replace
   a newer default. Versions such as `0.2.0-rc.1` remain prereleases.

Every release contains `backfill-ops.tar.gz` and `release.json`, plus the image
named by the manifest. The manifest records exact version, commit, OCI digest,
release-content digest, operations checksum, platform, and supported upgrade origins.
Enable GitHub's [release immutability](https://docs.github.com/en/code-security/how-tos/secure-your-supply-chain/establish-provenance-and-integrity/prevent-release-changes)
for server-enforced asset and tag protection. GitHub permits updating the
prerelease/latest metadata after publication while preserving immutable assets.
The archive includes only allowlisted operations files and `VERSION`; secrets,
backups, development state, and qualification fixtures are excluded.

The OCI digest identifies the container artifact. `/app/release.sha256` identifies
its release contents for execution evidence. They are deliberately separate values.
Maintainers do not copy these digests for routine releases; CI records them.

Only the supplied single-host deployment and `linux/amd64` are qualified by this
pipeline. Each routine candidate must retain the deployment configuration and
PostgreSQL major version. Infrastructure/configuration changes need a separate
reviewed maintenance path before claiming routine upgrade support. Initially,
each upgrade-supporting release declares one exact tested source, normally the previous stable release.

## Retry a failed release

Fix an external failure and rerun the original failed workflow run. Alternatively,
select **Publish Backfill release → Run workflow** and supply the original
40-character release commit SHA. The workflow checks out that commit, not today's
`main`. A commit that does not change `VERSION` is rejected.

Candidate images remain under a commit-specific tag. A draft's `release.json`
retains the exact image digest, so a retry can use the image even if the convenience
tag is missing. Existing release assets and version tags are compared and never
overwritten. Keep candidate image blobs and draft assets until publication is
complete; removing them is not a normal retry procedure.

If qualification fails, the draft remains undiscoverable by the operator's update
command and the previous stable release stays current. If publication succeeds but
anonymous downloads fail, the new release exists by its explicit version as a
pending prerelease while the old default stays current. Complete that same
release's public checks before promoting it. Diagnose private/public package visibility, missing assets, and
network failures without replacing the tested image.

If the implementation needs a code change, prepare a new version. Do not reuse a
version already bound to other bytes. Withdraw an abandoned candidate explicitly;
there is no automatic destructive cleanup or version/tag replacement command.

Release artifacts and immutable identities are also retained as workflow artifacts
for diagnosis. Keep financial evidence, databases, and provider credentials out of
release notes and public issue reports.

## Local release-tool checks

```sh
python3 -m unittest discover -s scripts/tests
python3 -m unittest discover -s tests
```

These tests cover manifest validation, archive integrity, publication retries,
operator state transitions, locking, and failure handling. Container qualification
runs separately through `scripts/qualify_self_hosting.sh` and
`scripts/qualify_upgrade.sh`. The PR fixture deliberately introduces a schema
change and failing migration; it is test evidence, not a publishable release or an
approved production baseline.
