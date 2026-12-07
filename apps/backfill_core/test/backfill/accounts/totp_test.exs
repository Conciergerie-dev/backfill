# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Accounts.TOTPTest do
  use Backfill.DataCase, async: true
  alias Backfill.Accounts.TOTP

  test "RFC 6238 SHA1 vector truncated to six digits" do
    assert TOTP.code("12345678901234567890", div(59, 30)) == "287082"
    assert TOTP.code("12345678901234567890", div(1_111_111_109, 30)) == "081804"
  end

  test "enrollment requires recent authentication and codes cannot replay" do
    user = Backfill.AccountsFixtures.user_fixture()
    secret = TOTP.generate_secret()
    code = TOTP.code(secret, div(System.system_time(:second), 30))
    assert {:error, :reauthenticate} = TOTP.enable(user, secret, code)

    assert {:ok, enabled} =
             TOTP.enable(%{user | authenticated_at: DateTime.utc_now()}, secret, code)

    assert enabled.totp_enabled
    assert {:error, :invalid_code} = TOTP.verify(enabled, code)
    assert {:error, :invalid_code} = TOTP.disable(enabled, "000000")
  end
end
