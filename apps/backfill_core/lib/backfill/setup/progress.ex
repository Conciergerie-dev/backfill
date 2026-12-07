# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Setup.Progress do
  @moduledoc """
  Schema for tracking setup progress through the 8-step checklist.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{
          id: binary(),
          step_key: String.t(),
          step_number: integer(),
          title: String.t(),
          description: String.t() | nil,
          status: String.t(),
          completed_at: DateTime.t() | nil,
          metadata: map(),
          inserted_at: DateTime.t(),
          updated_at: DateTime.t()
        }

  @status_values ~w(pending in_progress completed)

  schema "setup_progress" do
    field(:step_key, :string)
    field(:step_number, :integer)
    field(:title, :string)
    field(:description, :string)
    field(:status, :string, default: "pending")
    field(:completed_at, :utc_datetime_usec)
    field(:metadata, :map, default: %{})

    timestamps(type: :utc_datetime_usec)
  end

  @doc false
  def changeset(progress, attrs) do
    progress
    |> cast(attrs, [
      :step_key,
      :step_number,
      :title,
      :description,
      :status,
      :completed_at,
      :metadata
    ])
    |> validate_required([:step_key, :step_number, :title, :status])
    |> validate_inclusion(:status, @status_values)
    |> validate_number(:step_number, greater_than: 0)
    |> unique_constraint(:step_key)
  end

  @doc """
  Returns the list of valid status values.
  """
  def status_values, do: @status_values
end
