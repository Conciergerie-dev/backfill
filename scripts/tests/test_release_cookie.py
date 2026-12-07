# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

import hashlib
import hmac
import os
from pathlib import Path
import secrets
import subprocess
import unittest


TEMPLATE = Path(__file__).resolve().parents[2] / "rel" / "env.sh.eex"


class ReleaseCookieTests(unittest.TestCase):
    def launch(self, command, assertion, **settings):
        env = {"PATH": os.environ["PATH"], "RELEASE_COMMAND": command, **settings}
        return subprocess.run(
            ["sh", "-ec", '. "$1"\n' + assertion, "sh", str(TEMPLATE)],
            env=env, text=True, capture_output=True,
        )

    def test_installations_derive_distinct_cookies_for_both_server_and_rpc(self):
        for _ in range(2):
            secret = secrets.token_hex(64)
            expected = hmac.new(
                b"backfill/erlang-distribution/v1", secret.encode(), hashlib.sha256
            ).hexdigest()
            for command in ("start", "rpc", "eval"):
                result = self.launch(
                    command, 'test "$RELEASE_COOKIE" = "$EXPECTED_COOKIE"',
                    SECRET_KEY_BASE=secret, EXPECTED_COOKIE=expected,
                )
                self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "", ""))

    def test_explicit_cookie_is_preserved(self):
        cookie = secrets.token_hex()
        result = self.launch(
            "rpc", 'test "$RELEASE_COOKIE" = "$EXPECTED_COOKIE"',
            RELEASE_COOKIE=cookie, EXPECTED_COOKIE=cookie,
        )
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "", ""))

    def test_node_commands_require_an_installation_secret_but_metadata_does_not(self):
        for settings in ({}, {"SECRET_KEY_BASE": secrets.token_hex(8)}):
            result = self.launch("start", "exit 0", **settings)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("SECRET_KEY_BASE", result.stderr)

        for command in ("version", "--help", ""):
            result = self.launch(command, 'test -n "$RELEASE_COOKIE"')
            self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "", ""))
