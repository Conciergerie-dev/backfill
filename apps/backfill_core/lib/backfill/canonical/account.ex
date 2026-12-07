# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Account do
  @moduledoc """
  Canonical representation for financial accounts (Chart of Accounts).
  """

  alias Backfill.Canonical.Document, as: CanonicalDoc

  defstruct [
    # Identity fields
    :id,
    :source_id,
    :source_system,
    :connection_id,

    # Core fields
    :name,
    :code,
    :type,
    :sub_type,
    :slot,
    :subsidiary_id,
    :normal_balance,
    :description,
    :active,
    :currency,

    # Relationships (using canonical IDs)
    :parent_account_id,
    metadata: %{}
  ]

  @type t :: %__MODULE__{
          id: String.t() | nil,
          source_id: String.t() | nil,
          source_system: String.t() | nil,
          connection_id: String.t() | nil,
          name: String.t() | nil,
          code: String.t() | nil,
          type: String.t() | nil,
          sub_type: String.t() | nil,
          slot: String.t() | nil,
          subsidiary_id: String.t() | nil,
          normal_balance: String.t() | nil,
          description: String.t() | nil,
          active: boolean() | nil,
          currency: String.t() | nil,
          parent_account_id: String.t() | nil,
          metadata: map()
        }

  @doc """
  Transforms a validated payload struct into the canonical account representation.
  """
  def from_payload(payload) do
    %__MODULE__{
      id: payload.id,
      source_id: payload.source_id,
      source_system: payload.source_system || "api",
      connection_id: payload.connection_id,
      name: payload.name,
      code: Map.get(payload, :code),
      type: payload.type,
      sub_type: Map.get(payload, :sub_type),
      slot: Map.get(payload, :slot),
      subsidiary_id: Map.get(payload, :subsidiary_id),
      normal_balance: Map.get(payload, :normal_balance),
      parent_account_id: Map.get(payload, :parent_account_id),
      description: Map.get(payload, :description),
      active: Map.get(payload, :active),
      currency: Map.get(payload, :currency),
      metadata: payload.metadata || %{}
    }
  end

  @doc """
  Converts the canonical struct into a deeply string-keyed, serialization friendly map.
  """

  def to_map(%__MODULE__{} = canonical) do
    CanonicalDoc.to_serializable_map(canonical)
  end
end
