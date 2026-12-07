# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.ManualJournalCommandIdentity do
  @moduledoc "Stable server-authored identities for manual JournalEntry commands and effects."

  alias Backfill.Provenance.Digest

  def source_id(tenant_id, surface, command_key) do
    "manual-je:" <>
      Digest.component("manual-journal-source-id", %{
        "command_key" => command_key,
        "surface" => Atom.to_string(surface),
        "tenant_id" => tenant_id
      })
  end

  def line_ref(tenant_id, command_key, ordinal) when is_integer(ordinal) and ordinal > 0 do
    "manual-je-line:" <>
      Digest.component("manual-journal-line-ref", %{
        "command_key" => command_key,
        "ordinal" => ordinal,
        "tenant_id" => tenant_id
      })
  end

  def reversal_entry_id(tenant_id, original_id, command_key) do
    uuid_from_digest(
      Digest.component("manual-journal-reversal-id", %{
        "command_key" => command_key,
        "original_entry_id" => original_id,
        "tenant_id" => tenant_id
      })
    )
  end

  def reversal_source_id(source_id, command_key) do
    "#{source_id}:reversal:" <>
      Digest.component("manual-journal-reversal-source-id", command_key)
  end

  def command_digest(tenant_id, action, command_key, target_id) do
    Digest.component("manual-journal-root-command", %{
      "action" => Atom.to_string(action),
      "command_key" => command_key,
      "target_id" => target_id,
      "tenant_id" => tenant_id
    })
  end

  defp uuid_from_digest(hex) do
    <<raw::binary-size(16), _rest::binary>> = Base.decode16!(hex, case: :lower)
    <<a::binary-size(6), byte6, byte7, byte8, tail::binary-size(7)>> = raw
    byte6 = Bitwise.bor(Bitwise.band(byte6, 0x0F), 0x50)
    byte8 = Bitwise.bor(Bitwise.band(byte8, 0x3F), 0x80)
    Ecto.UUID.load!(a <> <<byte6, byte7, byte8>> <> tail)
  end
end
