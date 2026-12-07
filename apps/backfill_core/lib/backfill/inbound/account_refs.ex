# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.AccountRefs do
  @moduledoc """
  Shared validation that canonical account references on an inbound payload
  point at accounts that actually exist for the tenant.

  Used by reactors (the shared first-party create seam) so the REST API
  tools, and LiveView forms all reject unknown/malformed account ids with the
  same structured `invalid_payload` error instead of falling through to an
  opaque persistence failure.
  """

  alias Backfill.Domains.Ledger

  @doc """
  Validates that every `{field, account_id}` ref resolves to an existing account.

  `refs` is a list of `{field_name, account_id}` tuples. Returns `:ok` when all
  refs exist, or `{:error, errors}` where `errors` is a list of field-level
  maps suitable for an `invalid_payload` response. `nil` ids are treated as
  valid here — required-field validation is responsible for rejecting those.
  """
  def validate_existence(tenant_id, refs) when is_binary(tenant_id) and is_list(refs) do
    errors =
      Enum.flat_map(refs, fn {field, account_id} ->
        if account_exists?(tenant_id, account_id) do
          []
        else
          [
            %{
              "field" => to_string(field),
              "code" => "account_not_found",
              "message" => "#{field} account not found: #{account_id}"
            }
          ]
        end
      end)

    if errors == [], do: :ok, else: {:error, errors}
  end

  defp account_exists?(_tenant_id, nil), do: true

  defp account_exists?(tenant_id, account_id) when is_binary(account_id) do
    case Ecto.UUID.cast(account_id) do
      {:ok, _uuid} ->
        case Ledger.get_canonical_account(account_id, tenant: tenant_id, authorize?: false) do
          {:ok, nil} -> false
          {:ok, _account} -> true
          _ -> false
        end

      :error ->
        false
    end
  end

  defp account_exists?(_tenant_id, _account_id), do: false
end
