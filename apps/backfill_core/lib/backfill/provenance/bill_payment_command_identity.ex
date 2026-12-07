# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.BillPaymentCommandIdentity do
  @moduledoc false

  alias Backfill.Provenance.Digest

  @spec generated_source_id(atom(), String.t()) :: String.t()
  def generated_source_id(surface, command_key)
      when is_atom(surface) and is_binary(command_key) do
    {_scope, digest} =
      Digest.idempotency("bill-payment-generated-source:#{surface}", command_key)

    "#{surface}-#{digest}"
  end
end
