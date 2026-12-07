# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Errors.UserMessageTest do
  use ExUnit.Case, async: true

  alias Backfill.Errors.UserMessage

  @generic_error_message "An unexpected error occurred. Please retry or contact support if the issue persists."

  describe "sanitize/2" do
    test "keeps user-safe messages" do
      assert UserMessage.sanitize("Provider rejected the invoice total") ==
               "Provider rejected the invoice total"
    end

    test "replaces technical messages with the default fallback" do
      assert UserMessage.sanitize("** (FunctionClauseError) no function clause matching") ==
               @generic_error_message
    end

    test "supports a custom fallback" do
      assert UserMessage.sanitize("%{reason: :bad_shape}", fallback: "Review the error details.") ==
               "Review the error details."
    end
  end

  describe "truncate/2" do
    test "caps strings at the requested length with an ellipsis" do
      assert UserMessage.truncate("abcdef", 4) == "abc…"
    end

    test "leaves short strings unchanged" do
      assert UserMessage.truncate("abc", 4) == "abc"
    end
  end
end
