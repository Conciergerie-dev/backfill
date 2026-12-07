# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.FxRevaluationOperator do
  @moduledoc """
  Verified service-principal identity for the manual FX operator command.

  Authentication delegates to the existing tenant-bound API client bearer
  credential. The returned value intentionally contains no token or token hash.
  """

  import Ecto.Query

  alias Backfill.{Actor, ApiClients, Permissions, Repo}
  alias Backfill.ApiClients.ApiClient

  @derive {Inspect, only: [:api_client_id, :api_client_name, :scopes, :tenant_id]}
  @enforce_keys [
    :actor,
    :api_client_id,
    :api_client_name,
    :credential_proof,
    :scopes,
    :tenant_id
  ]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          actor: Actor.t(),
          api_client_id: Ecto.UUID.t(),
          api_client_name: String.t(),
          credential_proof: binary(),
          scopes: [String.t()],
          tenant_id: Ecto.UUID.t()
        }

  @doc "Authenticates a non-revoked, non-expired API client for one exact tenant."
  @spec authenticate(String.t() | nil, Ecto.UUID.t()) :: {:ok, t()} | {:error, map()}
  def authenticate(token, tenant_id) when is_binary(token) and is_binary(tenant_id) do
    case ApiClients.get_by_token(token) do
      %{tenant_id: ^tenant_id, tenant: tenant} = client ->
        actor =
          Actor.for_api_client(tenant,
            scopes: client.scopes || [],
            api_client_id: client.id,
            api_client_name: client.name
          )

        if Permissions.has_permission?(actor, "finance:write") and
             Permissions.has_permission?(actor, "ledger:write") do
          {:ok,
           %__MODULE__{
             actor: actor,
             api_client_id: client.id,
             api_client_name: client.name,
             credential_proof: credential_proof(client.token_hash),
             scopes: Enum.sort(client.scopes || []),
             tenant_id: tenant_id
           }}
        else
          {:error,
           %{
             type: :fx_revaluation_operator_forbidden,
             required_scopes: ["finance:write", "ledger:write"]
           }}
        end

      %{tenant_id: authenticated_tenant_id} ->
        {:error,
         %{
           type: :fx_revaluation_operator_tenant_mismatch,
           requested_tenant_id: tenant_id,
           authenticated_tenant_id: authenticated_tenant_id
         }}

      nil ->
        {:error, %{type: :fx_revaluation_operator_credential_invalid}}
    end
  end

  def authenticate(_token, _tenant_id),
    do: {:error, %{type: :fx_revaluation_operator_credential_required}}

  @doc "Revalidates the opaque authenticated operator proof before request approval."
  @spec revalidate(t()) :: :ok | {:error, map()}
  def revalidate(%__MODULE__{} = operator) do
    now = DateTime.utc_now()

    client =
      Repo.with_tenant(operator.tenant_id, fn ->
        ApiClient
        |> where(
          [client],
          client.id == ^operator.api_client_id and client.tenant_id == ^operator.tenant_id and
            is_nil(client.revoked_at) and (is_nil(client.expires_at) or client.expires_at > ^now)
        )
        |> Repo.one()
      end)

    if authenticates_client?(operator, client) do
      :ok
    else
      {:error, %{type: :fx_revaluation_operator_credential_invalid}}
    end
  end

  @doc "Checks an in-memory operator capability against a locked API client row."
  @spec authenticates_client?(t(), ApiClient.t() | nil) :: boolean()
  def authenticates_client?(
        %__MODULE__{actor: %Actor{tenant: %{id: actor_tenant_id}} = actor} = operator,
        %ApiClient{} = client
      ) do
    client_scopes = Enum.sort(client.scopes || [])

    expected_identity = %{
      actor_client_id: client.id,
      actor_client_name: client.name,
      actor_scopes: client_scopes,
      actor_tenant_id: client.tenant_id,
      client_id: client.id,
      client_name: client.name,
      operator_scopes: client_scopes,
      tenant_id: client.tenant_id
    }

    actual_identity = %{
      actor_client_id: actor.api_client_id,
      actor_client_name: actor.api_client_name,
      actor_scopes: Enum.sort(actor.scopes || []),
      actor_tenant_id: actor_tenant_id,
      client_id: operator.api_client_id,
      client_name: operator.api_client_name,
      operator_scopes: operator.scopes,
      tenant_id: operator.tenant_id
    }

    actual_identity == expected_identity and
      secure_proof?(operator.credential_proof, credential_proof(client.token_hash))
  end

  def authenticates_client?(_operator, _client), do: false

  defp credential_proof(token_hash),
    do: :crypto.hash(:sha256, ["fx-revaluation-operator-proof:v1:", token_hash])

  defp secure_proof?(proof, expected)
       when is_binary(proof) and byte_size(proof) == byte_size(expected),
       do: Plug.Crypto.secure_compare(proof, expected)

  defp secure_proof?(_proof, _expected), do: false
end
