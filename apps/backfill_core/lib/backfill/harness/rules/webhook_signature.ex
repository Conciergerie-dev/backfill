# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.WebhookSignature do
  @moduledoc """
  BF007: Structural check that webhook controllers participate in signature verification.

  Checks that webhook controller files:
  1. Read `conn.assigns[:raw_body]` or `conn.assigns.raw_body` (on a code line)
  2. Call a verification function (on a code line, excluding def/defp definitions)
  3. Don't decode the body before the first verification call

  This proves structural participation, not that every execution path verifies.
  """

  @behaviour Backfill.Harness.Rule

  alias Backfill.Harness.{Finding, Rule}

  @impl true
  def id, do: "BF007"

  @impl true
  def description, do: "Webhook controller missing signature verification"

  @impl true
  def severity, do: :error

  # Call-shaped patterns: function calls or pipelines, not bare substrings
  @verify_regex ~r/(verify_?\w*|validate_signature|check_signature)\s*[\(\.]/

  @impl true
  def check(file, contents) do
    lines = Rule.code_lines(contents)
    findings = []

    has_raw_body =
      Enum.any?(lines, fn {trimmed, _num} ->
        String.contains?(trimmed, "conn.assigns[:raw_body]") or
          String.contains?(trimmed, "conn.assigns.raw_body")
      end)

    has_verify = Enum.any?(lines, &verify_call?/1)

    findings =
      if not has_raw_body do
        [
          %Finding{
            rule: id(),
            severity: severity(),
            file: file,
            line: 1,
            message: "Webhook controller does not read conn.assigns[:raw_body]",
            suggestion: "Read raw_body from conn.assigns for signature verification"
          }
          | findings
        ]
      else
        findings
      end

    findings =
      if not has_verify do
        [
          %Finding{
            rule: id(),
            severity: severity(),
            file: file,
            line: 1,
            message: "Webhook controller has no signature verification function",
            suggestion: "Add signature verification before processing webhook payload"
          }
          | findings
        ]
      else
        findings
      end

    findings =
      if has_raw_body and has_verify do
        check_decode_before_verify(file, lines, findings)
      else
        findings
      end

    findings
  end

  defp check_decode_before_verify(file, lines, findings) do
    first_verify_line =
      Enum.find_value(lines, fn entry ->
        if verify_call?(entry), do: elem(entry, 1)
      end)

    first_decode_line =
      Enum.find_value(lines, fn {trimmed, num} ->
        if String.contains?(trimmed, "Jason.decode"), do: num
      end)

    if first_decode_line && first_verify_line && first_decode_line < first_verify_line do
      [
        %Finding{
          rule: id(),
          severity: severity(),
          file: file,
          line: first_decode_line,
          message: "Jason.decode called before signature verification",
          suggestion: "Verify the raw body signature before decoding"
        }
        | findings
      ]
    else
      findings
    end
  end

  # Matches verify-shaped calls but NOT def/defp definitions
  defp verify_call?({trimmed, _num}) do
    Regex.match?(@verify_regex, trimmed) and
      not Regex.match?(~r/^defp?\s/, trimmed)
  end
end
