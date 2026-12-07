# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.ResourceAttachment do
  @moduledoc """
  Injects a `has_many :attachments` relationship into an Ash resource,
  filtered by the resource's record type string.

  ## Usage

      defmodule MyResource do
        use Ash.Resource, ...
        use Backfill.ResourceAttachment, record_type: "invoice"
      end

  This adds:

      has_many :attachments, Backfill.Resources.Attachment do
        destination_attribute :record_id
        filter expr(record_type == "invoice")
      end

  No behavior change — just makes the relationship available for loading.
  """

  defmacro __using__(opts) do
    record_type = Keyword.fetch!(opts, :record_type)

    quote do
      relationships do
        has_many :attachments, Backfill.Resources.Attachment do
          destination_attribute(:record_id)
          read_action(:read_for_relationship)
          filter(record_type: unquote(record_type))
        end
      end
    end
  end
end
