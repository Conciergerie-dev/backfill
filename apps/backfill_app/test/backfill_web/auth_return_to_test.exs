# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.AuthReturnToTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.AuthReturnTo

  describe "safe_path/1" do
    test "allows local paths with query strings" do
      assert AuthReturnTo.safe_path("/invoices?status=open") == "/invoices?status=open"
    end

    test "rejects external URLs and backslash-normalized redirects" do
      assert is_nil(AuthReturnTo.safe_path("https://evil.example/invoices"))
      assert is_nil(AuthReturnTo.safe_path("/\\evil.example/invoices"))
      assert is_nil(AuthReturnTo.safe_path("\\\\evil.example\\invoices"))
    end

    test "rejects auth paths and control characters" do
      assert is_nil(AuthReturnTo.safe_path("/log-in"))
      assert is_nil(AuthReturnTo.safe_path("/invoices\nLocation:%20https://evil.example"))
    end

    test "rejects oversized local paths before they can be stored in the session cookie" do
      path = "/admin?bypass=" <> String.duplicate("a", 2_000)

      assert is_nil(AuthReturnTo.safe_path(path))
    end
  end
end
