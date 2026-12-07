# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Canonical.BankTransferLive.Provenance do
  @moduledoc """
  Server-owned command identity for authenticated BankTransfer LiveView mutations.
  """

  alias Backfill.Actor
  alias Backfill.TokenSalts

  @form_command_max_age 86_400

  def sign_form_command(live_action, actor, tenant_id, target_document_id, command_key) do
    Phoenix.Token.sign(
      BackfillWeb.Endpoint,
      TokenSalts.salt!(:bank_transfer_form_command),
      form_claims(live_action, actor, tenant_id, target_document_id, command_key)
    )
  end

  def verify_form_command(token, live_action, actor, tenant_id, target_document_id) do
    expected = form_claims(live_action, actor, tenant_id, target_document_id, nil)

    case Phoenix.Token.verify(
           BackfillWeb.Endpoint,
           TokenSalts.salt!(:bank_transfer_form_command),
           token,
           max_age: @form_command_max_age
         ) do
      {:ok, %{"command_key" => command_key} = claims} ->
        if Map.drop(claims, ["command_key"]) == Map.drop(expected, ["command_key"]) and
             match?({:ok, _uuid}, Ecto.UUID.cast(command_key)) do
          {:ok, command_key}
        else
          {:error, :form_command_identity_mismatch}
        end

      _invalid_or_expired ->
        {:error, :form_command_invalid}
    end
  end

  def form(action, target_document_id, command_key) do
    [
      surface: :ui,
      action: action,
      target_document_id: target_document_id,
      idempotency_scope: "bank_transfer:ui:form",
      idempotency_key: command_key,
      correlation_id: command_key,
      executor_id: "BackfillWeb.Canonical.BankTransferLive:save"
    ]
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
  end

  def lifecycle(action, target_document_id, command_seed) do
    command_key = "#{command_seed}:#{action}:#{target_document_id}"

    [
      surface: :ui,
      action: action,
      target_document_id: target_document_id,
      idempotency_scope: "bank_transfer:ui:lifecycle",
      idempotency_key: command_key,
      correlation_id: command_key,
      executor_id: "BackfillWeb.Canonical.BankTransferLive:#{action}"
    ]
  end

  def bulk(action, command_seed) when action in [:approve, :void] do
    command_key = "#{command_seed}:#{action}"

    [
      surface: :ui,
      action: if(action == :approve, do: :bulk_approve, else: :bulk_void),
      idempotency_scope: "bank_transfer:ui:bulk_lifecycle",
      idempotency_key: command_key,
      correlation_id: command_key,
      executor_id: "BackfillWeb.Canonical.BankTransferLive:bulk_#{action}"
    ]
  end

  defp form_claims(live_action, actor, tenant_id, target_document_id, command_key) do
    %{
      "action" => Atom.to_string(live_action),
      "actor_id" => Actor.user_id(actor),
      "command_key" => command_key,
      "target_document_id" => target_document_id,
      "tenant_id" => tenant_id
    }
  end
end
