# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.StoredIntegrity do
  @moduledoc """
  Fail-closed authentication of stored canonical history before structural writes.

  This verifier never repairs or normalizes stored rows. It proves one tenant-bound,
  contiguous, parent-linked document history and returns the exact immutable head
  with its authenticated content hash.
  """

  import Ecto.Query

  alias Backfill.Documents.Hash

  alias Backfill.Provenance.{
    CanonicalContent,
    Digest,
    DocumentTypeTransition,
    HookExecutionEvidence,
    Replayability
  }

  alias Backfill.Provenance.Codecs.Deposit, as: DepositCodec

  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalMutation, CanonicalVersion}

  @content_hash_version CanonicalContent.version()

  @type authenticated_head :: %{
          version: CanonicalVersion.t(),
          id: Ecto.UUID.t(),
          tenant_id: Ecto.UUID.t(),
          document_id: Ecto.UUID.t(),
          document_type: String.t(),
          version_sequence: pos_integer(),
          payload: map(),
          payload_hash: String.t(),
          content_hash: String.t(),
          provenance_coverage_state: atom()
        }

  @doc "Authenticates the complete stored history and returns its sole exact head."
  @spec current_head(Ecto.UUID.t(), Ecto.UUID.t(), [String.t()]) ::
          {:ok, authenticated_head()} | {:error, atom()}
  def current_head(tenant_id, document_id, allowed_document_types)
      when is_binary(tenant_id) and is_binary(document_id) and is_list(allowed_document_types) do
    {versions, mutations} =
      Repo.with_tenant(tenant_id, fn ->
        versions =
          CanonicalVersion
          |> where(
            [version],
            version.tenant_id == ^tenant_id and version.document_id == ^document_id
          )
          |> order_by([version], asc: version.version_sequence, asc: version.id)
          |> Repo.all()

        mutations =
          CanonicalMutation
          |> where(
            [mutation],
            mutation.tenant_id == ^tenant_id and mutation.document_id == ^document_id
          )
          |> order_by([mutation], asc: mutation.document_sequence, asc: mutation.id)
          |> Repo.all()

        {versions, mutations}
      end)

    with :ok <- require_versions(versions),
         :ok <- validate_rows(versions, tenant_id, document_id, allowed_document_types),
         :ok <- validate_sequence_and_lineage(versions),
         {:ok, head} <- require_head(versions),
         :ok <- validate_mutation_graph(mutations, versions, tenant_id, document_id),
         :ok <- validate_covered_links(versions, mutations) do
      {:ok, snapshot(head)}
    end
  rescue
    ArgumentError -> {:error, :stored_history_integrity_invalid}
  end

  def current_head(_tenant_id, _document_id, _allowed_document_types),
    do: {:error, :stored_history_integrity_invalid}

  @doc "Returns and verifies the typed canonical content hash for one immutable version."
  @spec content_hash(map()) :: String.t()
  def content_hash(version) when is_map(version) do
    computed = CanonicalContent.hash(version.document_type, version.payload)

    case version.canonical_content_hash do
      nil ->
        computed

      ^computed when version.canonical_content_hash_version == @content_hash_version ->
        computed

      _invalid ->
        raise ArgumentError, "canonical content hash is invalid"
    end
  end

  defp require_versions([]), do: {:error, :stored_history_missing}
  defp require_versions(_versions), do: :ok

  defp validate_rows(versions, tenant_id, document_id, allowed_document_types) do
    allowed = MapSet.new(allowed_document_types)

    if Enum.all?(versions, fn version ->
         version.tenant_id == tenant_id and version.document_id == document_id and
           MapSet.member?(allowed, version.document_type) and
           version.payload_hash == Hash.compute_hash(version.payload) and
           valid_content_hash?(version)
       end) do
      :ok
    else
      {:error, :stored_history_integrity_invalid}
    end
  end

  defp valid_content_hash?(version) do
    content_hash(version)
    true
  rescue
    ArgumentError -> false
  end

  defp validate_sequence_and_lineage(versions) do
    result =
      versions
      |> Enum.with_index(1)
      |> Enum.reduce_while(nil, fn {version, expected_sequence}, parent ->
        expected_parent_id = parent && parent.id

        if version.version_sequence == expected_sequence and
             version.parent_version_id == expected_parent_id do
          {:cont, version}
        else
          {:halt, :invalid}
        end
      end)

    if result == :invalid, do: {:error, :stored_history_integrity_invalid}, else: :ok
  end

  defp require_head(versions) do
    case Enum.filter(versions, &(&1.latest == true)) do
      [head] ->
        if head.id == List.last(versions).id,
          do: {:ok, head},
          else: {:error, :stored_history_head_invalid}

      _missing_or_ambiguous ->
        {:error, :stored_history_head_invalid}
    end
  end

  defp validate_mutation_graph(mutations, versions, tenant_id, document_id) do
    versions_by_id = Map.new(versions, &{&1.id, &1})

    valid? =
      mutations
      |> Enum.with_index(1)
      |> Enum.all?(fn {mutation, expected_sequence} ->
        mutation.tenant_id == tenant_id and mutation.document_id == document_id and
          mutation.document_sequence == expected_sequence and
          valid_mutation_digests?(mutation, versions_by_id) and
          valid_mutation_version_links?(mutation, versions_by_id)
      end)

    if valid?, do: :ok, else: {:error, :stored_mutation_graph_invalid}
  end

  # Reciprocal outcome/base/result validation is intentionally an ordered matrix.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp valid_mutation_version_links?(mutation, versions_by_id) do
    base = Map.get(versions_by_id, mutation.expected_base_version_id)
    result = Map.get(versions_by_id, mutation.result_version_id)

    valid_base? =
      case {mutation.expected_base_version_id, base} do
        {nil, nil} ->
          is_nil(mutation.expected_base_content_hash)

        {_base_id, %CanonicalVersion{} = version} ->
          version.document_id == mutation.document_id and
            base_content_hash_matches?(version, mutation.expected_base_content_hash) and
            (version.document_type == mutation.document_type or
               DocumentTypeTransition.authenticates_version_types?(
                 mutation,
                 version,
                 result
               ))

        _missing ->
          false
      end

    valid_result? =
      case {mutation.outcome, mutation.result_version_id, result} do
        {:version_created, _result_id, %CanonicalVersion{} = version} ->
          version.document_id == mutation.document_id and
            version.document_type == mutation.document_type and
            version.mutation_id == mutation.id and
            version.parent_version_id == mutation.expected_base_version_id and
            content_hash(version) == mutation.result_content_hash

        {outcome, nil, nil} when outcome in [:no_op, :quarantined, :rejected] ->
          is_nil(mutation.result_content_hash)

        _invalid ->
          false
      end

    valid_base? and valid_result?
  rescue
    _error -> false
  end

  defp validate_covered_links(versions, mutations) do
    mutations_by_id = Map.new(mutations, &{&1.id, &1})
    versions_by_id = Map.new(versions, &{&1.id, &1})

    if Enum.all?(versions, &valid_coverage_link?(&1, mutations_by_id, versions_by_id)) do
      :ok
    else
      {:error, :stored_history_coverage_invalid}
    end
  end

  defp valid_coverage_link?(
         %{provenance_coverage_state: :covered, provenance_coverage_reason: nil} = version,
         mutations,
         versions_by_id
       ) do
    case Map.get(mutations, version.mutation_id) do
      %CanonicalMutation{} = mutation ->
        mutation.result_version_id == version.id and mutation.document_id == version.document_id and
          mutation.document_type == version.document_type and
          mutation.result_content_hash == content_hash(version) and
          valid_mutation_digests?(mutation, versions_by_id)

      nil ->
        false
    end
  end

  defp valid_coverage_link?(
         %{mutation_id: nil, provenance_coverage_state: :legacy_unattributed},
         _mutations,
         _versions_by_id
       ),
       do: true

  defp valid_coverage_link?(
         %{
           mutation_id: nil,
           provenance_coverage_state: :unsupported,
           provenance_coverage_reason: reason
         },
         _mutations,
         _versions_by_id
       )
       when is_binary(reason) and reason != "",
       do: true

  defp valid_coverage_link?(_version, _mutations, _versions_by_id), do: false

  defp valid_mutation_digests?(mutation, versions_by_id) do
    HookExecutionEvidence.authenticates_stored?(
      mutation.command,
      mutation.read_set,
      mutation.command_codec_version
    ) and
      valid_transition_authority?(mutation, versions_by_id) and
      mutation.command_digest ==
        Digest.component(
          "command",
          mutation.command,
          Digest.max_component_bytes(),
          mutation.component_digest_codec_version
        ) and
      mutation.read_set_digest ==
        Digest.component(
          "read-set",
          mutation.read_set,
          Digest.max_component_bytes(),
          mutation.component_digest_codec_version
        ) and
      mutation.write_set_digest ==
        Digest.component(
          "write-set",
          mutation.write_set,
          Digest.max_component_bytes(),
          mutation.component_digest_codec_version
        ) and
      mutation.intent_digest ==
        Digest.mutation_intent(mutation, mutation.intent_digest_codec_version) and
      mutation.mutation_digest ==
        Digest.mutation(mutation, mutation.mutation_digest_codec_version) and
      Replayability.validate(
        mutation.command_codec_version,
        mutation.command,
        mutation.replayability,
        mutation.replayability_reason
      ) == :ok
  rescue
    _error -> false
  end

  defp valid_transition_authority?(
         %CanonicalMutation{
           operation: :document_type_transition,
           expected_base_version_id: base_id,
           result_version_id: result_id
         } = mutation,
         versions_by_id
       ) do
    base = Map.get(versions_by_id, base_id)
    result = result_id && Map.get(versions_by_id, result_id)

    DocumentTypeTransition.authenticates_version_types?(mutation, base, result)
  end

  defp valid_transition_authority?(_mutation, _versions_by_id), do: true

  # Pre-enforcement Deposit versions retained scale-preserving decimal strings,
  # while the registered Deposit codec authenticates their semantic decimal
  # value. `validate_rows/4` has already authenticated the raw stored payload
  # before this narrow, one-time legacy-base bridge accepts the codec hash.
  defp base_content_hash_matches?(version, expected_hash) do
    content_hash(version) == expected_hash or
      (is_nil(version.mutation_id) and legacy_deposit_base?(version) and
         version.document_type in ["deposit", "finance.deposit"] and
         DepositCodec.content_hash(version) == expected_hash)
  end

  defp legacy_deposit_base?(%{provenance_coverage_state: :legacy_unattributed}), do: true

  defp legacy_deposit_base?(%{
         provenance_coverage_state: :unsupported,
         provenance_coverage_reason: reason
       }),
       do:
         reason in [
           "mutation_context_not_propagated",
           "after_save_hook_legacy_unsupported"
         ]

  defp legacy_deposit_base?(_version), do: false

  defp snapshot(version) do
    %{
      version: version,
      id: version.id,
      tenant_id: version.tenant_id,
      document_id: version.document_id,
      document_type: version.document_type,
      version_sequence: version.version_sequence,
      payload: version.payload,
      payload_hash: version.payload_hash,
      content_hash: content_hash(version),
      provenance_coverage_state: version.provenance_coverage_state
    }
  end
end
