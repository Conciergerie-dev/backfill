# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Field do
  @moduledoc """
  Struct representing a single field in a data contract.

  Each canonical object's contract defines a list of these, and all channels
  (CSV, API, Web UI) derive their field definitions from them.
  """

  @type primitive_type ::
          :string
          | :uuid
          | :decimal
          | :integer
          | :boolean
          | :date
          | :datetime
          | :map

  @type nested_field :: t()

  @type field_type ::
          primitive_type()
          | {:object, [nested_field()]}
          | {:array, field_type()}

  @type t :: %__MODULE__{
          name: atom(),
          type: field_type(),
          required: boolean(),
          identity: boolean(),
          default: any(),
          source: atom() | nil,
          system: boolean(),
          composite: boolean(),
          computed: boolean(),
          enum_values: [String.t()] | nil,
          label: String.t() | nil,
          sortable: boolean(),
          doc: String.t() | nil
        }

  defstruct [
    :name,
    :type,
    :label,
    :default,
    :source,
    :enum_values,
    :doc,
    required: false,
    identity: false,
    system: false,
    composite: false,
    computed: false,
    sortable: false
  ]
end
