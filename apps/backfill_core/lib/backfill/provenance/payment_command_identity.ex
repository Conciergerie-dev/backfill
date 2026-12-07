# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.PaymentCommandIdentity do
  @moduledoc false

  alias Backfill.Provenance.Digest

  @generated_source_scope "payment-generated-source:api"

  @spec generated_source_id(String.t()) :: String.t()
  def generated_source_id(command_key) when is_binary(command_key) do
    {_scope, digest} = Digest.idempotency(@generated_source_scope, command_key)
    "api-#{digest}"
  end

  @spec generated_source_id(atom(), String.t()) :: String.t()
  def generated_source_id(:api, command_key) when is_binary(command_key),
    do: generated_source_id(command_key)

  def generated_source_id(surface, command_key)
      when is_atom(surface) and is_binary(command_key) do
    {_scope, digest} =
      Digest.idempotency("payment-generated-source:#{surface}", command_key)

    "#{surface}-#{digest}"
  end
end
