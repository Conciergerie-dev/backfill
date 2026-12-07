# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.RefundReceiptCommandIdentity do
  @moduledoc """
  Server-owned deterministic RefundReceipt source identity for ordinary commands.

  The ingress surface is part of the domain so the same accepted command
  retries to the same source locator without trusting client-supplied identity.
  """

  alias Backfill.Provenance.Digest

  @spec generated_source_id(atom(), String.t()) :: String.t()
  def generated_source_id(surface, command_key)
      when is_atom(surface) and is_binary(command_key) do
    {_scope, digest} =
      Digest.idempotency("refund-receipt-generated-source:#{surface}", command_key)

    "#{surface}-#{digest}"
  end
end
