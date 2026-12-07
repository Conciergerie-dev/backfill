# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.BankTransactionMutationAttempt do
  @moduledoc """
  Immutable accepted authority for one bank posting or unpost item.

  Actor/job identity remains normalized in the referenced mutation group. This
  row binds that group and root mutation to the exact bank head, selected target,
  application identity, account UUID reads, edge, and resulting bank head.
  """

  use Ecto.Schema

  alias Backfill.Provenance.Digest

  @primary_key {:id, Ecto.UUID, autogenerate: false}
  @foreign_key_type Ecto.UUID

  schema "bank_transaction_mutation_attempts" do
    field(:tenant_id, Ecto.UUID)
    field(:bank_transaction_id, Ecto.UUID)
    field(:mutation_group_id, Ecto.UUID)
    field(:root_mutation_id, Ecto.UUID)
    field(:predecessor_attempt_id, Ecto.UUID)
    field(:reverses_attempt_id, Ecto.UUID)
    field(:action, Ecto.Enum, values: [:post, :unpost])
    field(:group_kind, Ecto.Enum, values: [:ui, :api, :mcp, :system])
    field(:item_key, :string)
    field(:item_digest, :string)
    field(:authority, :map)
    field(:authority_digest, :string)
    field(:bank_head, :map)
    field(:result_bank_head, :map)
    field(:target_document_type, :string)
    field(:target_document_id, Ecto.UUID)
    field(:target_version_id, Ecto.UUID)
    field(:target_content_hash, :string)
    field(:document_edge_id, Ecto.UUID)
    field(:accepted_at, :utc_datetime_usec)
    timestamps(updated_at: false, type: :utc_datetime_usec)
  end

  @doc "Checks the stored digests and their bindings to this accepted attempt."
  def valid_authority?(%__MODULE__{authority: %{"state" => state}} = attempt)
      when is_map(state) do
    valid_envelope?(
      attempt.authority,
      "bank_transaction_mutation_authority",
      "bank-transaction-mutation-authority"
    ) and
      attempt.authority_digest == attempt.authority["digest"] and
      bound_fields?(state, %{
        "attempt_id" => attempt.id,
        "action" => Atom.to_string(attempt.action),
        "predecessor_attempt_id" => attempt.predecessor_attempt_id,
        "reverses_attempt_id" => attempt.reverses_attempt_id,
        "bank_head" => attempt.bank_head,
        "item_key" => attempt.item_key,
        "target_document_type" => attempt.target_document_type
      }) and
      valid_source?(attempt, state) and valid_stored_target?(attempt, state, state["target"]) and
      valid_reversal_binding?(attempt, state)
  end

  def valid_authority?(_attempt), do: false

  defp valid_source?(attempt, %{"item" => item, "group" => group}) do
    valid_bank_head?(attempt.bank_head) and valid_bank_head?(attempt.result_bank_head) and
      attempt.bank_head["id"] == attempt.bank_transaction_id and
      bound_fields?(item, %{"bank_transaction_id" => attempt.bank_transaction_id}) and
      attempt.item_digest == Digest.component("bank-transaction-batch-item", item) and
      bound_fields?(group, %{
        "id" => attempt.mutation_group_id,
        "tenant_id" => attempt.tenant_id,
        "group_kind" => Atom.to_string(attempt.group_kind)
      })
  end

  defp valid_source?(_attempt, _state), do: false

  defp bound_fields?(state, expected) when is_map(state),
    do: Enum.all?(expected, fn {field, value} -> state[field] == value end)

  defp bound_fields?(_state, _expected), do: false

  defp valid_envelope?(
         %{"kind" => kind, "schema_version" => 1, "digest" => digest, "state" => state},
         kind,
         component
       )
       when is_map(state), do: digest == Digest.component(component, state)

  defp valid_envelope?(_envelope, _kind, _component), do: false

  defp valid_bank_head?(%{"digest" => digest, "state" => state})
       when is_binary(digest) and is_map(state),
       do: digest == Digest.component("bank-transaction-head", state)

  defp valid_bank_head?(_head), do: false

  @target_resources %{
    "finance.expense" => "expense",
    "finance.payment" => "payment",
    "finance.bill_payment" => "bill_payment",
    "finance.deposit" => "deposit",
    "finance.bank_transfer" => "bank_transfer"
  }

  defp valid_stored_target?(attempt, state, target) when is_map(target) do
    resource = @target_resources[attempt.target_document_type]

    target["document_id"] in [nil, attempt.target_document_id] and
      is_binary(resource) and target["resource"] == resource and
      valid_mode?(attempt.action, target["mode"]) and
      valid_application?(resource, attempt, state) and valid_edge?(resource, attempt, state)
  end

  defp valid_stored_target?(_attempt, _state, _target), do: false

  defp valid_mode?(:post, mode), do: mode in ["create", "update"]
  defp valid_mode?(:unpost, mode), do: mode == "reversal"

  defp valid_application?(resource, attempt, state) when resource in ["payment", "bill_payment"],
    do:
      valid_application_authority?(
        attempt,
        state["application_authority"],
        state["application_evidence"],
        attempt.action
      )

  defp valid_application?(_resource, _attempt, state), do: is_nil(state["application_authority"])

  defp valid_edge?(resource, attempt, state) do
    edge = state["edge_identity"]

    expected_types =
      case {resource, attempt.action, get_in(state, ["item", "selection", "kind"])} do
        {resource, _, _} when resource in ["payment", "bill_payment"] -> ["matches"]
        {"expense", :unpost, _} -> ["causes", "matches"]
        {"expense", :post, "standard"} -> ["causes"]
        {"expense", :post, "expense_application"} -> ["matches"]
        {resource, _, _} when resource in ["deposit", "bank_transfer"] -> ["causes"]
        _ -> []
      end

    bound_fields?(edge, %{
      "source_document_type" => "bank_transaction",
      "source_document_id" => attempt.bank_transaction_id,
      "target_document_type" => resource,
      "target_locator" => state["target_locator"]
    }) and
      edge["edge_type"] in expected_types
  end

  defp valid_reversal_binding?(%{action: :post, reverses_attempt_id: nil} = attempt, state) do
    predecessor = state["predecessor_attempt"]

    is_nil(state["reverses_attempt"]) and
      case attempt.predecessor_attempt_id do
        nil ->
          is_nil(predecessor)

        predecessor_id ->
          is_map(predecessor) and predecessor["id"] == predecessor_id and
            predecessor["action"] == "unpost" and
            predecessor["tenant_id"] == attempt.tenant_id and
            predecessor["bank_transaction_id"] == attempt.bank_transaction_id
      end
  end

  defp valid_reversal_binding?(
         %{action: :unpost, reverses_attempt_id: prior_id} = attempt,
         state
       )
       when is_binary(prior_id) do
    prior = state["reverses_attempt"]

    is_nil(attempt.predecessor_attempt_id) and is_nil(state["predecessor_attempt"]) and
      is_map(prior) and prior["id"] == prior_id and prior["action"] == "post" and
      prior["tenant_id"] == attempt.tenant_id and
      prior["bank_transaction_id"] == attempt.bank_transaction_id and
      prior["document_edge_id"] == attempt.document_edge_id and
      prior["target_document_id"] == attempt.target_document_id
  end

  defp valid_reversal_binding?(_attempt, _state), do: false

  @doc "Verifies the application evidence bound to a payment or bill payment attempt."
  def valid_application_authority?(attempt, authority, evidence, action)
      when is_map(authority) and is_map(evidence) do
    {authority_kind, authority_component, evidence_kind, evidence_component, extra_fields} =
      case attempt.target_document_type do
        "finance.payment" ->
          {"payment_application_authority", "payment-application-authority",
           "payment_application", "payment-application-evidence",
           ["allocations", "customer_id", "payment_amount"]}

        "finance.bill_payment" ->
          {"bill_payment_application_authority", "bill-payment-application-authority",
           "bill_payment_application", "bill-payment-application-evidence",
           ["allocations", "vendor_id", "bill_payment_amount"]}
      end

    authority_state = authority["state"]
    evidence_state = evidence["state"]
    expected_action = if(action == :post, do: "apply", else: "void")

    valid_envelope?(authority, authority_kind, authority_component) and
      valid_envelope?(evidence, evidence_kind, evidence_component) and
      Map.drop(evidence_state, extra_fields) == authority_state and
      bound_fields?(authority_state, %{
        "tenant_id" => attempt.tenant_id,
        "action" => expected_action,
        "root_action" => get_in(attempt.authority, ["state", "command_action"]),
        "target_locator" => get_in(attempt.authority, ["state", "target_locator"])
      })
  end

  def valid_application_authority?(_attempt, _authority, _evidence, _action), do: false
end
