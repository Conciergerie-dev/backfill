# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.DownloadHeadersTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.DownloadHeaders

  describe "content_type/1" do
    test "keeps allowlisted download types" do
      assert DownloadHeaders.content_type("application/pdf") == "application/pdf"
    end

    test "falls back to binary for executable or unknown types" do
      assert DownloadHeaders.content_type("text/html") == "application/octet-stream"
      assert DownloadHeaders.content_type("image/svg+xml") == "application/octet-stream"
    end
  end

  describe "content_disposition/2" do
    test "normalizes path separators and header-breaking characters" do
      header = DownloadHeaders.content_disposition("attachment", "../bad\r\n\"semi;slash\\.csv")

      assert header ==
               ~s(attachment; filename="bad___semi_slash_.csv"; filename*=UTF-8''bad___semi_slash_.csv)
    end

    test "includes an RFC 5987 encoded unicode filename" do
      header = DownloadHeaders.content_disposition("inline", "résumé 2026.pdf")

      assert header =~ ~s(inline; filename="r_sum_ 2026.pdf")
      assert header =~ "filename*=UTF-8''r%C3%A9sum%C3%A9%202026.pdf"
    end
  end
end
