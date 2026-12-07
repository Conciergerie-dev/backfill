# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.DocumentTypeTransitionCodec do
  @moduledoc """
  Retained structural codec for authenticated legacy document-type transitions.

  The command intentionally contains only identities and hashes. Canonical payload
  content remains in the immutable base and result versions and is never copied
  into transition evidence.
  """

  @id "mutation_provenance.document_type_transition"
  @version 1
  @reason "document_type_transition_requires_structural_interpretation"

  @doc "Returns the structural command discriminator."
  def id, do: @id

  @doc "Returns the retained structural command version."
  def version, do: @version

  @doc "Returns the versions retained for retry verification."
  def retained_versions, do: [@version]

  @doc "Builds bounded transition command evidence."
  def build!(transition, base, result_content_hash)
      when is_map(transition) and is_map(base) and is_binary(result_content_hash) do
    command = %{
      "codec" => @id,
      "codec_version" => @version,
      "operation" => "document_type_transition",
      "resource_id" => Atom.to_string(transition.resource_id),
      "document_id" => base.document_id,
      "observed_document_type" => base.document_type,
      "from_document_type" => transition.from_document_type,
      "to_document_type" => transition.to_document_type,
      "expected_base_version_id" => base.id,
      "expected_base_content_hash" => base.content_hash,
      "result_content_hash" => result_content_hash
    }

    case classify(command) do
      {:unsupported, @reason} -> command
      _invalid -> raise ArgumentError, "invalid document-type transition command"
    end
  end

  @doc "Classifies structural transitions as retained but not automatically replayable."
  # Every bounded field is required so retained commands cannot acquire implicit defaults.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def classify(%{
        "codec" => @id,
        "codec_version" => @version,
        "operation" => "document_type_transition",
        "resource_id" => resource_id,
        "document_id" => document_id,
        "observed_document_type" => observed,
        "from_document_type" => from,
        "to_document_type" => to,
        "expected_base_version_id" => base_id,
        "expected_base_content_hash" => base_hash,
        "result_content_hash" => result_hash
      })
      when is_binary(resource_id) and resource_id != "" and is_binary(document_id) and
             is_binary(observed) and observed != "" and is_binary(from) and from != "" and
             is_binary(to) and to != "" and from != to and is_binary(base_id) and
             is_binary(base_hash) and byte_size(base_hash) == 64 and is_binary(result_hash) and
             byte_size(result_hash) == 64 do
    {:unsupported, @reason}
  end

  def classify(_command), do: {:unsupported, "document_type_transition_schema_unsupported"}

  @doc "Returns the authenticated base read-set."
  def read_set(transition, base) do
    %{
      "document_head" => %{
        "document_id" => base.document_id,
        "version_id" => base.id,
        "version_sequence" => base.version_sequence,
        "document_type" => base.document_type,
        "content_hash" => base.content_hash,
        "payload_hash" => base.payload_hash,
        "coverage_state" => to_string(base.provenance_coverage_state)
      },
      "transition_authority" => %{
        "resource_id" => Atom.to_string(transition.resource_id),
        "from_document_type" => transition.from_document_type,
        "to_document_type" => transition.to_document_type
      }
    }
  end

  @doc "Returns the sole structural write."
  def write_set(transition) do
    %{
      "document_type" => %{
        "operation" => "transition",
        "from" => transition.from_document_type,
        "to" => transition.to_document_type
      }
    }
  end
end
