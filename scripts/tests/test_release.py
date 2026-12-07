# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

"""Contract and retry safety tests; actual container upgrades run in qualification CI."""

from contextlib import redirect_stdout
import hashlib
import io
import json
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import package_release
import publish_release
import release
from release_contract import validate_manifest, version_key

IMAGE = "ghcr.io/backfill-io/backfill@sha256:" + "a" * 64
CONTENT = "sha256:" + "b" * 64
REVISION = "c" * 40


def manifest(version="0.1.0"):
    return {"format_version": 1, "version": version, "git_revision": REVISION,
            "image": IMAGE, "release_digest": CONTENT, "ops_sha256": "d" * 64,
            "platforms": ["linux/amd64"], "upgrade_from": []}


class ContractTests(unittest.TestCase):
    def test_semver_ordering_and_invalid_aliases(self):
        versions = ["0.1.0", "0.2.0-rc.2", "0.2.0-rc.10", "0.2.0", "0.10.0", "1.0.0"]
        self.assertEqual(versions, sorted(reversed(versions), key=version_key))
        for version in ["latest", "v0.2.0", "01.2.0", "0.2.0-rc.01", "0.2.0+build"]:
            with self.subTest(version=version), self.assertRaises(ValueError):
                version_key(version)

    def test_remote_metadata_rejects_mutable_or_foreign_images(self):
        for image in ["ghcr.io/backfill-io/backfill:v0.1.0", IMAGE.replace("backfill-io", "other"),
                      "localhost:5000/backfill@sha256:" + "a" * 64]:
            with self.subTest(image=image), self.assertRaises(ValueError):
                validate_manifest({**manifest(), "image": image})
        self.assertEqual(validate_manifest({**manifest(), "image": image}, allow_local=True)["image"], image)

    def test_malformed_manifests_fail_with_an_actionable_error(self):
        for invalid in (None, [], {}, {**manifest(), "version": None},
                        {**manifest(), "format_version": True},
                        {**manifest(), "upgrade_from": [{}]}):
            with self.subTest(manifest=invalid), self.assertRaises(ValueError):
                validate_manifest(invalid)

    def test_origin_must_be_exact_and_older(self):
        target = manifest("0.2.0")
        origin = {key: manifest()[key] for key in ("version", "image", "release_digest")}
        validate_manifest({**target, "upgrade_from": [origin]})
        with self.assertRaises(ValueError):
            validate_manifest({**target, "upgrade_from": [{**origin, "version": "0.2.0"}]})
        with self.assertRaises(ValueError):
            validate_manifest({**target, "upgrade_from": [origin, origin]})
        with self.assertRaises(ValueError):
            validate_manifest({**target, "platforms": ["linux/arm64"]})


class PackageTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name) / "source"
        self.output = Path(self.temporary.name) / "release"
        (self.root / "ops").mkdir(parents=True)
        for name in package_release.OPS_FILES:
            (self.root / "ops" / name).write_text(f"reviewed {name}\n")
        (self.root / "VERSION").write_text("0.2.0\n")
        upgrade = self.root / "apps/backfill_core/lib/backfill/release/upgrade.ex"
        upgrade.parent.mkdir(parents=True)
        upgrade.write_text("canonical upgrade module\n")
        (self.root / "ops/.env").write_text("SECRET=never distribute\n")
        (self.root / "ops/identity.age").write_text("never distribute\n")

    def package(self, **kwargs):
        return package_release.package(self.root, self.output, IMAGE, CONTENT, REVISION, **kwargs)

    def test_package_is_deterministic_and_contains_only_allowlisted_files(self):
        result = self.package()
        archive = (self.output / "backfill-ops.tar.gz").read_bytes()
        self.assertEqual(self.package(), result)
        self.assertEqual(result["ops_sha256"], hashlib.sha256(archive).hexdigest())
        with tarfile.open(fileobj=io.BytesIO(archive)) as bundle:
            self.assertEqual(set(bundle.getnames()), set(package_release.OPS_FILES) | {"VERSION", "upgrade.ex"})
            self.assertEqual(bundle.extractfile("VERSION").read(), b"0.2.0\n")
            self.assertEqual(bundle.getmember("backfill").mode, 0o755)
            self.assertEqual(bundle.getmember(".env.example").mode, 0o644)
            self.assertTrue(all(member.mtime == 0 and member.isreg() for member in bundle))

    def test_different_retry_bytes_are_rejected_without_overwriting_either_asset(self):
        self.package()
        before = {path.name: path.read_bytes() for path in self.output.iterdir()}
        (self.root / "ops/README.md").write_text("different bytes\n")
        with self.assertRaisesRegex(ValueError, "Refusing to replace"):
            self.package()
        self.assertEqual(before, {path.name: path.read_bytes() for path in self.output.iterdir()})

    def test_symlink_and_missing_files_are_rejected(self):
        file = self.root / "ops/Caddyfile"
        file.unlink()
        with self.assertRaisesRegex(ValueError, "Missing or unsafe"):
            self.package()
        file.symlink_to(self.root / "ops/.env")
        with self.assertRaisesRegex(ValueError, "Missing or unsafe"):
            self.package()

    def test_only_exact_source_identity_is_exported(self):
        source = Path(self.temporary.name) / "source.json"
        source.write_text(json.dumps(manifest()))
        result = self.package(upgrade_from=source)
        self.assertEqual(result["upgrade_from"], [{"version": "0.1.0", "image": IMAGE, "release_digest": CONTENT}])


class PublicationTests(unittest.TestCase):
    def setUp(self):
        output = redirect_stdout(io.StringIO())
        output.__enter__()
        self.addCleanup(output.__exit__, None, None, None)

    def test_image_checks_require_version_labels_and_compiled_version(self):
        details = [{"Config": {"Labels": {"org.opencontainers.image.version": "0.2.0",
                                          "org.opencontainers.image.revision": REVISION}},
                    "Os": "linux", "Architecture": "amd64"}]
        with patch.object(publish_release, "run", side_effect=[None, json.dumps(details), "0.2.0", "16.0 0.1.0"]):
            with self.assertRaisesRegex(ValueError, "compiled OTP release version"):
                publish_release.check_image(IMAGE, "0.2.0", REVISION)
        with patch.object(publish_release, "run", side_effect=[None, json.dumps(details), "0.2.0", "16.0 0.2.0", CONTENT]):
            self.assertEqual(publish_release.check_image(IMAGE, "0.2.0", REVISION), CONTENT)

    def test_resolve_resumes_stable_version_pending_public_verification(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "VERSION").write_text("0.2.0\n")
            (root / "docs/releases").mkdir(parents=True)
            (root / "docs/releases/0.2.0.md").write_text("Reviewed release notes\n")
            source = manifest()
            candidate = {**manifest("0.2.0"), "upgrade_from": [publish_release.origin_identity(source)]}
            pending = {"tag_name": "v0.2.0", "draft": False, "prerelease": True}
            previous = {"tag_name": "v0.1.0", "draft": False, "prerelease": False}
            parent_version = subprocess.CompletedProcess([], 0, "0.1.0\n", "")
            with patch.object(publish_release, "ROOT", root), \
                 patch.object(publish_release, "run", return_value=REVISION), \
                 patch.object(publish_release.subprocess, "run", return_value=parent_version), \
                 patch.object(publish_release, "github", side_effect=[pending, previous]), \
                 patch.object(publish_release, "fetch_release", side_effect=[candidate, source]):
                publish_release.resolve("backfill-io/backfill", root / "artifacts")
            state = json.loads((root / "artifacts/pipeline.json").read_text())
            self.assertEqual(state["version"], "0.2.0")
            self.assertEqual(state["source_revision"], source["git_revision"])

    def test_first_alpha_stages_a_fresh_install_and_retries_without_selecting_a_new_origin(self):
        self.assert_fresh_install_stage_and_retry("0.2.0-alpha.1")

    def test_first_numbered_release_resumes_partial_draft_upload_before_the_tag_exists(self):
        self.assert_fresh_install_stage_and_retry("0.2.0")

    def test_draft_lookup_distinguishes_missing_release_from_inaccessible_repository_or_changed_tag(self):
        repo, tag = "backfill-io/backfill", "v0.2.0"
        with patch.object(publish_release, "github", return_value=None), \
             patch.object(publish_release, "run", return_value=json.dumps({"data": {"repository": {"release": None}}})):
            self.assertIsNone(publish_release.release_by_tag(repo, tag, missing_ok=True))
            with self.assertRaisesRegex(ValueError, "not found"):
                publish_release.release_by_tag(repo, tag)
        with patch.object(publish_release, "github", return_value=None), \
             patch.object(publish_release, "run", return_value=json.dumps({"data": {"repository": None}})), \
             self.assertRaisesRegex(ValueError, "Cannot access"):
            publish_release.release_by_tag(repo, tag, missing_ok=True)
        found = {"data": {"repository": {"release": {"databaseId": 17}}}}
        with patch.object(publish_release, "github", side_effect=[None, {"tag_name": "v0.3.0"}]), \
             patch.object(publish_release, "run", return_value=json.dumps(found)), \
             self.assertRaisesRegex(ValueError, "tag changed"):
            publish_release.release_by_tag(repo, tag, missing_ok=True)

    def assert_fresh_install_stage_and_retry(self, version):
        repo = "backfill-io/backfill"
        tag = f"v{version}"
        draft = {"tag_name": tag, "draft": True, "prerelease": "-" in version, "target_commitish": REVISION}
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "VERSION").write_text(version)
            (root / "docs/releases").mkdir(parents=True)
            (root / f"docs/releases/{version}.md").write_text("Fresh installs only.")
            for name in ("ops", "apps"):
                (root / name).symlink_to(publish_release.ROOT / name, target_is_directory=True)
            output = root / "artifacts"
            parent = "a" * 40

            draft_id = None
            remote_assets = {}
            interrupt_upload = True

            def github(repository, endpoint, missing_ok=False):
                self.assertEqual(repository, repo)
                if missing_ok and endpoint in (f"releases/tags/{tag}", "releases/latest"):
                    return None
                self.assertEqual(endpoint, f"releases/{draft_id}")
                self.assertIsNotNone(draft_id)
                return {**draft, "assets": [{"name": name} for name in remote_assets]}

            def fake_run(*args, **_kwargs):
                nonlocal draft_id
                if args == ("git", "rev-parse", "HEAD^1"):
                    return parent
                if args == ("git", "rev-parse", "HEAD"):
                    return REVISION
                if args[0] == "git":
                    return
                if args[:3] == ("gh", "api", "graphql"):
                    self.assertIn(f"tag={tag}", args)
                    record = {"databaseId": draft_id} if draft_id is not None else None
                    return json.dumps({"data": {"repository": {"release": record}}})
                if args[:3] == ("gh", "release", "create"):
                    self.assertIsNone(draft_id, "the retry must reuse the existing draft")
                    draft_id = 17
                elif args[:3] == ("gh", "release", "upload"):
                    asset = Path(args[-1])
                    if interrupt_upload and asset.name == "backfill-ops.tar.gz":
                        raise OSError("upload interrupted")
                    self.assertNotIn(asset.name, remote_assets)
                    remote_assets[asset.name] = asset.read_bytes()
                elif args[:3] == ("gh", "release", "download"):
                    name = args[args.index("--pattern") + 1]
                    (Path(args[args.index("--dir") + 1]) / name).write_bytes(remote_assets[name])
                else:
                    self.fail(f"Unexpected command: {args}")

            with patch.object(publish_release, "ROOT", root), patch.object(publish_release, "run", side_effect=fake_run), \
                 patch.object(publish_release.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, "0.1.0", "")), \
                 patch.object(publish_release, "github", side_effect=github), \
                 patch.object(publish_release, "check_image", return_value=CONTENT):
                publish_release.resolve(repo, output)
                state = json.loads((output / "pipeline.json").read_text())
                self.assertIsNone(state["source_revision"])
                self.assertEqual(state["check_base"], parent)
                with patch.object(publish_release, "image_digest", return_value=IMAGE.split("@")[1]), \
                     self.assertRaisesRegex(OSError, "upload interrupted"):
                    publish_release.stage(output, state)
                candidate = publish_release.verify_bundle(output / "candidate")
                self.assertEqual(candidate["upgrade_from"], [])
                self.assertEqual(candidate["version"], version)
                self.assertEqual(set(remote_assets), {"release.json"})
                (root / ".github").mkdir()
                (root / ".github/release-baseline.json").write_text(json.dumps({
                    "release": manifest(), "ops_url": "https://example.org/ops",
                }))
                retry = root / "retry"
                interrupt_upload = False
                with patch.object(publish_release, "download") as download, \
                     patch.object(publish_release, "image_digest") as image_digest:
                    publish_release.resolve(repo, retry)
                    retry_state = json.loads((retry / "pipeline.json").read_text())
                    self.assertEqual(retry_state, state)
                    publish_release.stage(retry, retry_state)
                    download.assert_not_called()
                    image_digest.assert_not_called()
                self.assertEqual(remote_assets, {name: (output / "candidate" / name).read_bytes()
                                                 for name in publish_release.ASSETS})

    def test_missing_or_invalid_upgrade_origin_cannot_downgrade_qualification(self):
        repo = "backfill-io/backfill"
        alpha = "0.2.0-alpha.1"
        origin = manifest()
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            with patch.object(publish_release, "ROOT", root), patch.object(publish_release, "github", return_value=None):
                for version in ("0.1.1", "0.2.1", "0.3.0", "1.0.0",
                                "0.2.0-beta.1", "0.2.0-rc.1", "0.2.0-alphabet.1"):
                    with self.subTest(version=version), self.assertRaisesRegex(ValueError, "Upgrade qualification"):
                        publish_release.resolve_upgrade_source(repo, root, version, None)
                    with self.subTest(staged=version), self.assertRaisesRegex(ValueError, "requires an upgrade origin"):
                        publish_release.resolve_upgrade_source(repo, root, version, manifest(version))
                for version in (alpha, "0.2.0"):
                    candidate = {**manifest(version), "upgrade_from": [publish_release.origin_identity(origin)]}
                    with self.subTest(lost_origin=version), self.assertRaisesRegex(ValueError, "Upgrade qualification"):
                        publish_release.resolve_upgrade_source(repo, root, version, candidate)
                (root / ".github").mkdir()
                baseline = root / ".github/release-baseline.json"
                baseline.write_text("{}")
                for version in (alpha, "0.2.0"):
                    with self.subTest(invalid_baseline=version), self.assertRaises(KeyError):
                        publish_release.resolve_upgrade_source(repo, root, version, None)

    def test_releases_use_the_previous_published_stable_as_their_upgrade_origin(self):
        repo = "backfill-io/backfill"
        for version, source_version in (("0.2.0-alpha.1", "0.1.0"), ("0.2.0", "0.1.0"), ("0.2.1", "0.2.0")):
            with self.subTest(version=version), tempfile.TemporaryDirectory() as temporary:
                output = Path(temporary)
                source = manifest(source_version)
                stable = {"draft": False, "prerelease": False, "tag_name": f"v{source_version}"}
                with patch.object(publish_release, "github", return_value=stable) as github, \
                     patch.object(publish_release, "fetch_release", return_value=source) as fetch:
                    self.assertEqual(publish_release.resolve_upgrade_source(repo, output, version, None), source)
                github.assert_called_once_with(repo, "releases/latest", missing_ok=True)
                fetch.assert_called_once_with(repo, stable, output / "source")

    def test_first_numbered_release_rejects_an_equal_or_newer_published_origin(self):
        for source_version in ("0.2.0", "0.2.1"):
            with self.subTest(source_version=source_version), tempfile.TemporaryDirectory() as temporary:
                stable = {"draft": False, "prerelease": False, "tag_name": f"v{source_version}"}
                with patch.object(publish_release, "github", return_value=stable), \
                     patch.object(publish_release, "fetch_release", return_value=manifest(source_version)):
                    with self.assertRaisesRegex(ValueError, "newer than"):
                        publish_release.resolve_upgrade_source("backfill-io/backfill", Path(temporary), "0.2.0", None)

    def test_retry_upgrade_from_an_explicitly_approved_published_alpha(self):
        alpha = manifest("0.2.0-alpha.1")
        origin = publish_release.origin_identity(alpha)
        stable_candidate = {**manifest("0.2.0"), "upgrade_from": [origin]}
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / ".github").mkdir()
            record = root / ".github/release-baseline.json"
            record.write_text(json.dumps({"release": alpha, "ops_url": "https://example.org/ops"}))
            published = {"draft": False, "prerelease": True, "tag_name": "v0.2.0-alpha.1"}
            with patch.object(publish_release, "ROOT", root), patch.object(publish_release, "github", return_value=published), \
                 patch.object(publish_release, "download"), patch.object(publish_release, "verify_bundle"):
                source = publish_release.resolve_upgrade_source(
                    "backfill-io/backfill", root, "0.2.0", stable_candidate)
                self.assertEqual(source, alpha)
                record.unlink()
                with self.assertRaisesRegex(ValueError, "Upgrade qualification"):
                    publish_release.resolve_upgrade_source("backfill-io/backfill", root, "0.2.0", stable_candidate)

    def test_first_stable_release_uses_the_approved_source_revision_as_its_check_base(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            def git(*args):
                return subprocess.check_output(
                    ["git", "-c", "user.name=Test", "-c", "user.email=test@example.com", *args],
                    cwd=root, text=True,
                ).strip()

            git("init", "-q", "-b", "main")
            (root / "VERSION").write_text("0.1.0\n")
            git("add", "VERSION")
            git("commit", "-qm", "Reviewed baseline")
            source = {**manifest(), "git_revision": git("rev-parse", "HEAD")}
            git("commit", "-q", "--allow-empty", "-m", "Intermediate commit")
            (root / "VERSION").write_text("0.2.0\n")
            (root / "docs/releases").mkdir(parents=True)
            (root / "docs/releases/0.2.0.md").write_text("Reviewed release notes\n")
            baseline = {"release": source, "ops_url": "https://example.org/ops"}
            (root / ".github").mkdir()
            record = root / ".github/release-baseline.json"
            record.write_text(json.dumps(baseline))
            git("add", ".")
            git("commit", "-qm", "Release")
            git("update-ref", "refs/remotes/origin/main", "HEAD")
            with patch.object(publish_release, "ROOT", root), patch.object(publish_release, "github", return_value=None), \
                 patch.object(publish_release, "release_by_tag", return_value=None), \
                 patch.object(publish_release, "download"), patch.object(publish_release, "verify_bundle"):
                output = root / "artifacts"
                publish_release.resolve("backfill-io/backfill", output)
                state = json.loads((output / "pipeline.json").read_text())
                self.assertEqual(state["source_revision"], source["git_revision"])
                self.assertEqual(state["check_base"], source["git_revision"])
                self.assertEqual(json.loads((output / "source/release.json").read_text()), source)

    def test_registry_outage_is_not_mistaken_for_missing_candidate(self):
        result = subprocess.CompletedProcess([], 1, "", "unauthorized: authentication required")
        with patch.object(publish_release.subprocess, "run", return_value=result), self.assertRaisesRegex(ValueError, "Cannot inspect"):
            publish_release.image_digest("candidate")

    def test_stage_retry_uses_retained_digest_without_rebuilding(self):
        with tempfile.TemporaryDirectory() as temporary:
            output = Path(temporary)
            (output / "existing").mkdir()
            (output / "existing/release.json").write_text(json.dumps(
                {**manifest("0.2.0"), "upgrade_from": [publish_release.origin_identity(manifest())]}
            ))
            state = {"repository": "backfill-io/backfill", "version": "0.2.0", "revision": REVISION, "source_revision": REVISION}
            record = {"tag_name": "v0.2.0", "assets": [], "draft": True}
            with patch.object(publish_release, "image_digest") as image_digest, \
                 patch.object(publish_release, "check_image", return_value=CONTENT), \
                 patch.object(publish_release, "package") as package, \
                 patch.object(publish_release, "github", return_value=record), \
                 patch.object(publish_release, "compare_remote_assets", return_value=set(publish_release.ASSETS)), \
                 patch.object(publish_release, "run") as run:
                publish_release.stage(output, state)
                image_digest.assert_not_called()
                run.assert_not_called()
                self.assertEqual(package.call_args.args[2], IMAGE)
                self.assertEqual(package.call_args.args[-1], output / "source/release.json")

    def test_stage_refuses_to_upload_to_an_empty_draft_targeting_another_commit(self):
        state = {"repository": "backfill-io/backfill", "version": "0.2.0", "revision": REVISION, "source_revision": None}
        draft = {"tag_name": "v0.2.0", "draft": True, "target_commitish": "f" * 40, "assets": []}
        with tempfile.TemporaryDirectory() as temporary, \
             patch.object(publish_release, "image_digest", return_value=IMAGE.split("@")[1]), \
             patch.object(publish_release, "check_image", return_value=CONTENT), \
             patch.object(publish_release, "package"), \
             patch.object(publish_release, "release_by_tag", return_value=draft), \
             patch.object(publish_release, "run") as run:
            with self.assertRaisesRegex(ValueError, "commit|revision"):
                publish_release.stage(Path(temporary), state)
            run.assert_not_called()

    def test_missing_candidate_and_exact_digest(self):
        missing = subprocess.CompletedProcess([], 1, "", "manifest unknown")
        found = subprocess.CompletedProcess([], 0, CONTENT + "\n", "")
        with patch.object(publish_release.subprocess, "run", side_effect=[missing, found]):
            self.assertIsNone(publish_release.image_digest("candidate"))
            self.assertEqual(publish_release.image_digest("candidate"), CONTENT)

    def test_existing_git_tag_cannot_move(self):
        existing = {"object": {"type": "commit", "sha": "f" * 40}}
        with patch.object(publish_release, "github", return_value=existing), patch.object(publish_release, "run") as run:
            with self.assertRaisesRegex(ValueError, "Refusing to move"):
                publish_release.ensure_tag("backfill-io/backfill", "v0.2.0", REVISION)
            run.assert_not_called()

    def test_draft_retry_rejects_conflicting_asset(self):
        with tempfile.TemporaryDirectory() as temporary:
            candidate = Path(temporary)
            (candidate / "release.json").write_text("qualified bytes")
            release_record = {"tag_name": "v0.2.0", "assets": [{"name": "release.json"}]}
            def fake_download(*args, **_kwargs):
                directory = Path(args[args.index("--dir") + 1])
                (directory / "release.json").write_text("different remote bytes")
            with patch.object(publish_release, "run", side_effect=fake_download):
                with self.assertRaisesRegex(ValueError, "Refusing to overwrite"):
                    publish_release.compare_remote_assets("backfill-io/backfill", release_record, candidate, permit_missing=True)

    def test_publish_checks_public_assets_before_latest_and_prerelease_never_becomes_latest(self):
        for version in ("0.2.0", "0.2.0-rc.1", "0.2.0-alpha.1"):
            with self.subTest(version=version), tempfile.TemporaryDirectory() as temporary:
                output = Path(temporary)
                candidate = output / "candidate"
                candidate.mkdir()
                for name in publish_release.ASSETS:
                    (candidate / name).write_bytes(b"tested bytes")
                release_record = {"tag_name": f"v{version}", "assets": [], "draft": True}
                calls = []
                def github(_repo, endpoint, **_kwargs):
                    return {f"releases/tags/v{version}": None, "releases/17": release_record,
                            "releases/latest": None}[endpoint]

                def fake_run(*args, **_kwargs):
                    calls.append(args)
                    if args[:3] == ("gh", "api", "graphql"):
                        return json.dumps({"data": {"repository": {"release": {"databaseId": 17}}}})
                def public_download(_url, path):
                    calls.append(("anonymous_download", path.name))
                    path.write_bytes(b"tested bytes")
                state = {"repository": "backfill-io/backfill", "version": version, "revision": REVISION}
                with patch.object(publish_release, "verify_bundle", return_value=manifest(version)), \
                     patch.object(publish_release, "github", side_effect=github), \
                     patch.object(publish_release, "compare_remote_assets"), \
                     patch.object(publish_release, "check_image", return_value=CONTENT), \
                     patch.object(publish_release, "ensure_tag"), \
                     patch.object(publish_release, "image_digest", return_value=IMAGE.split("@")[1]), \
                     patch.object(publish_release, "run", side_effect=fake_run), \
                     patch.object(publish_release, "download", side_effect=public_download):
                    publish_release.publish(output, state)
                latest_calls = [i for i, call in enumerate(calls) if "--latest" in call]
                if "-" in version:
                    self.assertEqual(latest_calls, [])
                else:
                    self.assertEqual(len(latest_calls), 1)
                    self.assertIn("--prerelease=false", calls[latest_calls[0]])
                    self.assertGreater(latest_calls[0], max(i for i, call in enumerate(calls) if call[0] == "anonymous_download"))

    def test_older_pending_release_or_immutable_retry_cannot_replace_newer_latest(self):
        for pending in (True, False):
            with self.subTest(pending=pending), tempfile.TemporaryDirectory() as temporary:
                output = Path(temporary)
                candidate = output / "candidate"
                candidate.mkdir()
                for name in publish_release.ASSETS:
                    (candidate / name).write_bytes(b"tested bytes")
                state = {"repository": "backfill-io/backfill", "version": "0.2.0", "revision": REVISION}
                record = {"tag_name": "v0.2.0", "assets": [], "draft": False, "prerelease": pending, "immutable": True}
                latest = {"tag_name": "v0.3.0", "draft": False, "prerelease": False}
                with patch.object(publish_release, "verify_bundle", return_value=manifest("0.2.0")), \
                     patch.object(publish_release, "github", side_effect=[record, latest]), \
                     patch.object(publish_release, "compare_remote_assets"), \
                     patch.object(publish_release, "check_image", return_value=CONTENT), \
                     patch.object(publish_release, "ensure_tag"), \
                     patch.object(publish_release, "image_digest", return_value=IMAGE.split("@")[1]), \
                     patch.object(publish_release, "run") as run, \
                     patch.object(publish_release, "download", side_effect=lambda _url, path: path.write_bytes(b"tested bytes")):
                    publish_release.publish(output, state)
                    mutations = [call.args for call in run.call_args_list if call.args[:3] == ("gh", "release", "edit")]
                    self.assertFalse(any("--latest" in call for call in mutations))
                    if pending:
                        self.assertEqual(len(mutations), 1)
                        self.assertIn("--prerelease=false", mutations[0])
                        self.assertIn("--latest=false", mutations[0])
                    else:
                        self.assertEqual(mutations, [])

    def test_corrupt_public_download_leaves_previous_latest(self):
        with tempfile.TemporaryDirectory() as temporary:
            output = Path(temporary)
            candidate = output / "candidate"
            candidate.mkdir()
            (candidate / "release.json").write_bytes(b"tested bytes")
            state = {"repository": "backfill-io/backfill", "version": "0.2.0", "revision": REVISION}
            record = {"tag_name": "v0.2.0", "assets": [], "draft": True}
            with patch.object(publish_release, "verify_bundle", return_value=manifest("0.2.0")), \
                 patch.object(publish_release, "github", return_value=record), \
                 patch.object(publish_release, "compare_remote_assets"), \
                 patch.object(publish_release, "check_image", return_value=CONTENT), \
                 patch.object(publish_release, "ensure_tag"), \
                 patch.object(publish_release, "image_digest", return_value=IMAGE.split("@")[1]), \
                 patch.object(publish_release, "run") as run, \
                 patch.object(publish_release, "download", side_effect=lambda _url, path: path.write_bytes(b"wrong bytes")):
                with self.assertRaisesRegex(ValueError, "Public release asset differs"):
                    publish_release.publish(output, state)
                self.assertFalse(any("--latest" in call.args for call in run.call_args_list))
                self.assertTrue(any("--prerelease=true" in call.args for call in run.call_args_list))
                self.assertFalse(any("--prerelease=false" in call.args for call in run.call_args_list))


class MaintainerTests(unittest.TestCase):
    def test_fresh_install_notes_and_focused_installation_test_credentials(self):
        for version in ("0.2.0-alpha.1", "0.2.0"):
            with self.subTest(version=version):
                self.assert_fresh_install_preparation(version)

    def assert_fresh_install_preparation(self, version):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "VERSION").write_text("0.1.0\n")
            def fake_run(*args, **_kwargs):
                if args[:3] == ("git", "rev-parse", "HEAD") or args[:3] == ("git", "rev-parse", "origin/main"):
                    return REVISION
                if args[:3] == ("gh", "repo", "view"):
                    return "backfill-io/backfill"
                if args[:3] == ("gh", "release", "list"):
                    return "[]"
                return ""
            environment = {"DB_USER": "backfill_app", "DB_PASSWORD": "app-secret",
                           "DB_NAME": "backfill_dev", "MIX_ENV": "dev",
                           "MIGRATION_DB_USER": "release_maintenance", "MIGRATION_DB_PASSWORD": "maintenance-secret"}
            with patch.object(release, "ROOT", root), \
                 patch.object(release, "run", side_effect=fake_run), \
                 patch.object(release.subprocess, "run") as test_process, \
                 patch.dict(release.os.environ, environment, clear=True):
                release.prepare(version)
                notes = (root / f"docs/releases/{version}.md").read_text()
                self.assertIn("Fresh installs only", notes)
                if version == "0.2.0":
                    self.assertNotIn("alpha", notes.lower())
                self.assertNotIn("approved baseline required", notes)
                self.assertNotIn("./backfill rollback", notes)
                test_process.assert_called_once()
                passed = test_process.call_args.kwargs["env"]
                self.assertEqual(passed["DB_USER"], "release_maintenance")
                self.assertEqual(passed["DB_PASSWORD"], "maintenance-secret")
                self.assertEqual(passed["DB_NAME"], "backfill_test")
                self.assertEqual(passed["MIX_ENV"], "test")
                self.assertEqual(release.os.environ["DB_USER"], "backfill_app")
                self.assertEqual(release.os.environ["DB_NAME"], "backfill_dev")

    def test_invalid_version_and_dirty_checkout_do_not_create_branch_or_publish(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "VERSION").write_text("0.1.0\n")
            with patch.object(release, "ROOT", root), patch.object(release, "run", return_value=" M file") as run:
                with self.assertRaises(ValueError):
                    release.prepare("0.1.0")
                run.assert_not_called()
                with self.assertRaisesRegex(ValueError, "Commit or stash"):
                    release.prepare("0.2.0")
                self.assertEqual(run.call_count, 1)
                self.assertEqual((root / "VERSION").read_text(), "0.1.0\n")


if __name__ == "__main__":
    unittest.main()
