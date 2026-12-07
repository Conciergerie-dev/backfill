# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.ResourcePropagation do
  @moduledoc """
  Resource-neutral trusted group and event construction.

  Registered specs provide the resource discriminator, codec, and document
  adapter. Canonical payload metadata cannot select any trusted identity.
  """

  import Ecto.Query

  alias Backfill.Actor

  alias Backfill.Provenance.{
    Digest,
    GlMutationRegistry,
    MutationContext,
    MutationEventContext,
    StoredIntegrity
  }

  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalMutation, CanonicalVersion, LedgerMutationGroup}
  alias Backfill.TenantContext

  @actor_surfaces [:ui, :api, :mcp]

  @doc "Builds a trusted actor group for one registered resource action."
  @spec actor_context(term(), Actor.t(), :ui | :api | :mcp, atom(), String.t(), keyword()) ::
          {:ok, MutationContext.t()} | {:error, term()}
  def actor_context(reference, actor, surface, action, command_key, opts \\ [])

  def actor_context(reference, %Actor{} = actor, surface, action, command_key, opts)
      when surface in @actor_surfaces and is_atom(action) and is_binary(command_key) do
    with {:ok, spec} <- GlMutationRegistry.fetch_provenance_spec(reference),
         true <- action in spec.actor_actions() do
      release_identity =
        System.get_env("BACKFILL_RELEASE_DIGEST") ||
          Application.get_env(:backfill_core, :release_digest) ||
          "backfill_core:" <> to_string(Application.spec(:backfill_core, :vsn) || "unknown")

      resource_name = spec.resource() |> Module.split() |> List.last()
      scope = spec.event_scope()

      idempotency_scope =
        Keyword.get(opts, :idempotency_scope, "#{scope}:#{surface}:#{action}")

      accepted =
        accepted_actor_group(
          Actor.tenant_id(actor),
          idempotency_scope,
          command_key
        )

      context_opts =
        [
          executor_id:
            Keyword.get(opts, :executor_id, "Backfill.#{resource_name}/#{surface}/#{action}"),
          executor_version: Keyword.get(opts, :executor_version, release_identity),
          executor_digest: Keyword.get(opts, :executor_digest, release_identity),
          idempotency_scope: idempotency_scope,
          idempotency_key: command_key,
          correlation_id: Keyword.get(opts, :correlation_id),
          accepted_at: Keyword.get(opts, :accepted_at, DateTime.utc_now())
        ]
        |> accepted_actor_context_opts(accepted)

      {:ok, MutationContext.for_actor(actor, surface, context_opts)}
    else
      false -> {:error, {:resource_actor_command_not_supported, reference, surface, action}}
      {:error, _reason} = error -> error
    end
  rescue
    error in ArgumentError ->
      {:error, {:invalid_resource_provenance, reference, Exception.message(error)}}
  end

  def actor_context(reference, %Actor{}, surface, action, _command_key, _opts)
      when surface not in @actor_surfaces or not is_atom(action),
      do: {:error, {:resource_actor_command_not_supported, reference, surface, action}}

  def actor_context(_reference, %Actor{}, _surface, _action, _command_key, _opts),
    do: {:error, :resource_command_idempotency_key_required}

  def actor_context(_reference, _actor, _surface, _action, _command_key, _opts),
    do: {:error, :provenance_actor_required}

  defp accepted_actor_context_opts(opts, nil), do: opts

  defp accepted_actor_context_opts(opts, %LedgerMutationGroup{} = accepted) do
    opts
    |> Keyword.put(:id, accepted.id)
    |> Keyword.put(:executor_version, accepted.executor_version)
    |> Keyword.put(:executor_digest, accepted.executor_digest)
    |> Keyword.put(:accepted_at, accepted.accepted_at)
  end

  # The release digest is evidence about the deployment that first accepted a
  # command, not part of a retry caller's mutable identity. Rehydrate the
  # immutable release envelope before rebuilding its request digest so an
  # accepted API/UI/MCP command survives a rolling release. Keep the current
  # executor ID and correlation token so cross-tool and grouped-target intent
  # changes still fail the existing command-identity checks.
  defp accepted_actor_group(tenant_id, idempotency_scope, command_key) do
    {scope, key_hash} = Digest.idempotency(idempotency_scope, command_key)

    TenantContext.with(tenant_id, fn ->
      Repo.with_tenant(tenant_id, fn ->
        LedgerMutationGroup
        |> where(
          [group],
          group.tenant_id == ^tenant_id and group.idempotency_scope == ^scope and
            group.idempotency_key_hash == ^key_hash and
            group.group_kind in ^@actor_surfaces
        )
        |> Repo.one()
      end)
    end)
  end

  @doc "Looks up a previously accepted group and event for an actor command in its tenant."
  def accepted_actor_mutation(
        spec,
        tenant_id,
        %MutationContext{tenant_id: tenant_id} = context,
        event_key
      ) do
    attrs = MutationContext.to_group_attributes(context)

    {scope, key_hash} =
      Digest.idempotency("#{context.idempotency_scope}:#{spec.event_scope()}", event_key)

    Repo.with_tenant(tenant_id, fn ->
      from(group in LedgerMutationGroup,
        join: mutation in CanonicalMutation,
        on: mutation.mutation_group_id == group.id and mutation.tenant_id == group.tenant_id,
        where:
          group.tenant_id == ^tenant_id and group.idempotency_scope == ^attrs.idempotency_scope and
            group.idempotency_key_hash == ^attrs.idempotency_key_hash,
        where:
          mutation.event_idempotency_scope == ^scope and
            mutation.event_idempotency_key_hash == ^key_hash,
        select: {group, mutation}
      )
      |> Repo.one()
    end)
  end

  def accepted_actor_mutation(_spec, _tenant_id, %MutationContext{}, _event_key), do: nil

  @doc "Builds a resource-scoped event while preserving the accepted base on retry."
  @spec event_context(term(), MutationContext.t(), map(), String.t(), keyword()) ::
          {:ok, MutationEventContext.t()} | {:error, term()}
  def event_context(reference, context, payload, event_key, opts \\ [])

  def event_context(reference, %MutationContext{} = context, payload, event_key, opts)
      when is_map(payload) and is_binary(event_key) and is_list(opts) do
    with {:ok, spec} <- GlMutationRegistry.fetch_provenance_spec(reference) do
      normalized_payload = spec.codec().normalize_payload(payload)

      TenantContext.with(context.tenant_id, fn ->
        with_tenant_event_context(spec, context, normalized_payload, event_key, opts)
      end)
    end
  rescue
    error in ArgumentError ->
      {:error, {:invalid_resource_provenance, reference, Exception.message(error)}}
  end

  def event_context(_reference, %MutationContext{}, _payload, _event_key, _opts),
    do: {:error, :resource_event_idempotency_key_required}

  @doc """
  Binds an authorized path target to its canonical locator and authenticated head.

  Legacy document types are returned as an explicit transition requirement so an
  ingress host can append the registered structural transition before constructing
  its first resource-writer event.
  """
  @spec bind_update_target(term(), Ecto.UUID.t(), map(), Ecto.UUID.t()) ::
          {:ok, %{document: struct(), base: CanonicalVersion.t()}}
          | {:transition_required,
             %{document: struct(), from_document_type: String.t(), to_document_type: String.t()}}
          | {:error, term()}
  def bind_update_target(reference, tenant_id, payload, target_document_id)
      when is_binary(tenant_id) and is_map(payload) and is_binary(target_document_id) do
    with {:ok, spec} <- GlMutationRegistry.fetch_provenance_spec(reference) do
      normalized_payload = spec.codec().normalize_payload(payload)
      bind_update_target_with_tenant(spec, tenant_id, normalized_payload, target_document_id)
    end
  rescue
    error in ArgumentError ->
      {:error, {:invalid_resource_provenance, reference, Exception.message(error)}}

    Ecto.MultipleResultsError ->
      {:error, :resource_update_target_ambiguous}
  end

  def bind_update_target(_reference, _tenant_id, _payload, _target_document_id),
    do: {:error, :resource_update_target_required}

  defp bind_update_target_with_tenant(spec, tenant_id, payload, target_document_id) do
    TenantContext.with(tenant_id, fn ->
      Repo.with_tenant(tenant_id, fn ->
        bind_exact_update_target(spec, tenant_id, payload, target_document_id)
      end)
    end)
  end

  defp bind_exact_update_target(spec, tenant_id, payload, target_document_id) do
    with {:ok, document} <-
           resolve_update_target(spec, tenant_id, payload, target_document_id) do
      current_version(spec, tenant_id, document.id)
      |> update_target_binding(document)
    end
  end

  defp update_target_binding({:ok, base}, document),
    do: {:ok, %{document: document, base: base}}

  defp update_target_binding(
         {:error,
          {:resource_document_type_transition_required, from_document_type, to_document_type}},
         document
       ) do
    {:transition_required,
     %{
       document: document,
       from_document_type: from_document_type,
       to_document_type: to_document_type
     }}
  end

  defp update_target_binding({:error, _reason} = error, _document), do: error

  defp with_tenant_event_context(spec, context, payload, event_key, opts) do
    Repo.with_tenant(context.tenant_id, fn ->
      build_event_context(spec, context, payload, event_key, opts)
    end)
  end

  defp build_event_context(spec, context, payload, event_key, opts) do
    group_attrs = MutationContext.to_group_attributes(context)
    event_scope = "#{context.idempotency_scope}:#{spec.event_scope()}"
    {_scope, event_key_hash} = Digest.idempotency(event_scope, event_key)
    group = find_group(context.tenant_id, group_attrs)
    existing = group && find_mutation(context.tenant_id, group.id, event_scope, event_key_hash)
    target_document_id = Keyword.get(opts, :target_document_id)

    state = %{
      event_scope: event_scope,
      group: group,
      group_attrs: group_attrs,
      target: target_document_id
    }

    with :ok <- lock_expected_base_target(context.tenant_id, target_document_id, opts) do
      locked_event_context(existing, spec, context, payload, event_key, opts, state)
    end
  end

  defp locked_event_context(
         %CanonicalMutation{} = mutation,
         spec,
         context,
         payload,
         event_key,
         opts,
         state
       ) do
    with :ok <- validate_group_request(state.group, state.group_attrs),
         true <- mutation.document_type == spec.document_type(),
         :ok <-
           validate_existing_target(
             spec,
             context.tenant_id,
             payload,
             state.target,
             mutation
           ),
         :ok <- validate_accepted_expected_base(opts, mutation) do
      {:ok,
       MutationEventContext.new!(context,
         event_idempotency_scope: state.event_scope,
         event_idempotency_key: event_key,
         group_ordinal: mutation.group_ordinal,
         expected_base_version_id: mutation.expected_base_version_id,
         expected_base_content_hash: mutation.expected_base_content_hash,
         causation_mutation_id: mutation.causation_mutation_id,
         root_mutation_id: mutation.root_mutation_id,
         accepted_at: mutation.accepted_at
       )}
    else
      false -> {:error, :resource_mutation_document_type_mismatch}
      {:error, _reason} = error -> error
    end
  end

  defp locked_event_context(nil, spec, context, payload, event_key, opts, state) do
    codec = spec.codec()

    with :ok <- validate_group_request(state.group, state.group_attrs),
         {:ok, base} <- current_base(spec, context.tenant_id, payload, state.target),
         :ok <-
           validate_current_expected_base(
             spec,
             context.tenant_id,
             payload,
             state.target,
             base,
             opts
           ) do
      {:ok,
       MutationEventContext.new!(context,
         event_idempotency_scope: state.event_scope,
         event_idempotency_key: event_key,
         group_ordinal: next_ordinal(context.tenant_id, state.group),
         expected_base_version_id: base && base.id,
         expected_base_content_hash: base && codec.content_hash(base),
         causation_mutation_id: Keyword.get(opts, :causation_mutation_id),
         root_mutation_id: Keyword.get(opts, :root_mutation_id),
         accepted_at: context.accepted_at
       )}
    end
  end

  defp find_group(tenant_id, attrs) do
    LedgerMutationGroup
    |> where(
      [group],
      group.tenant_id == ^tenant_id and group.idempotency_scope == ^attrs.idempotency_scope and
        group.idempotency_key_hash == ^attrs.idempotency_key_hash
    )
    |> Repo.one()
  end

  defp find_mutation(tenant_id, group_id, scope, key_hash) do
    CanonicalMutation
    |> where(
      [mutation],
      mutation.tenant_id == ^tenant_id and mutation.mutation_group_id == ^group_id and
        mutation.event_idempotency_scope == ^scope and
        mutation.event_idempotency_key_hash == ^key_hash
    )
    |> Repo.one()
  end

  defp validate_group_request(nil, _attrs), do: :ok

  defp validate_group_request(%LedgerMutationGroup{request_digest: digest}, %{
         request_digest: digest
       }),
       do: :ok

  defp validate_group_request(%LedgerMutationGroup{}, _attrs),
    do: {:error, :group_idempotency_conflict}

  defp next_ordinal(_tenant_id, nil), do: 1

  defp next_ordinal(tenant_id, group) do
    CanonicalMutation
    |> where(
      [mutation],
      mutation.tenant_id == ^tenant_id and mutation.mutation_group_id == ^group.id
    )
    |> select([mutation], fragment("COALESCE(MAX(?), 0)", mutation.group_ordinal))
    |> Repo.one()
    |> Kernel.+(1)
  end

  defp current_base(spec, tenant_id, payload, nil) do
    codec = spec.codec()
    adapter = spec.adapter()
    locator = codec.target_locator!(payload)

    case adapter.locate_document(tenant_id, locator) do
      nil -> {:ok, nil}
      document -> current_version(spec, tenant_id, document.id)
    end
  end

  defp current_base(spec, tenant_id, payload, target_document_id)
       when is_binary(target_document_id) do
    with {:ok, document} <- resolve_update_target(spec, tenant_id, payload, target_document_id) do
      current_version(spec, tenant_id, document.id)
    end
  end

  defp current_base(_spec, _tenant_id, _payload, _target_document_id),
    do: {:error, :resource_update_target_required}

  defp validate_existing_target(_spec, _tenant_id, _payload, nil, _mutation), do: :ok

  defp validate_existing_target(spec, tenant_id, payload, target_document_id, mutation) do
    with {:ok, document} <-
           resolve_update_target(spec, tenant_id, payload, target_document_id),
         true <- mutation.document_id == document.id do
      :ok
    else
      false -> {:error, :resource_update_target_mismatch}
      {:error, _reason} = error -> error
    end
  end

  defp lock_expected_base_target(tenant_id, target_document_id, opts) do
    case expected_base_authority(opts) do
      :none ->
        :ok

      {:ok, _expected} when is_binary(target_document_id) ->
        if Repo.in_transaction?() do
          Repo.document_version_xact_lock(tenant_id, target_document_id)
        else
          {:error, :resource_expected_base_transaction_required}
        end

      {:ok, _expected} ->
        {:error, :resource_expected_base_target_required}

      {:error, _reason} = error ->
        error
    end
  end

  defp validate_accepted_expected_base(opts, mutation) do
    case expected_base_authority(opts) do
      :none ->
        :ok

      {:ok, expected} ->
        if accepted_expected_base_matches?(expected, mutation),
          do: :ok,
          else: {:error, :resource_expected_base_mismatch}

      {:error, _reason} = error ->
        error
    end
  end

  defp validate_current_expected_base(
         spec,
         tenant_id,
         payload,
         target_document_id,
         base,
         opts
       ) do
    case expected_base_authority(opts) do
      :none ->
        :ok

      {:ok, expected} ->
        codec = spec.codec()
        current_hash = base && codec.content_hash(base)

        with true <- current_expected_base_matches?(expected, base, current_hash),
             :ok <-
               validate_current_document_hash(
                 spec,
                 tenant_id,
                 payload,
                 target_document_id,
                 base,
                 expected.content_hash
               ) do
          :ok
        else
          false -> {:error, :resource_expected_base_mismatch}
          {:error, _reason} = error -> error
        end

      {:error, _reason} = error ->
        error
    end
  end

  defp expected_base_authority(opts) do
    has_version_id? = Keyword.has_key?(opts, :expected_base_version_id)
    has_content_hash? = Keyword.has_key?(opts, :expected_base_content_hash)
    base_hash = Keyword.get(opts, :expected_base_content_hash)
    version_id = Keyword.get(opts, :expected_base_version_id)

    cond do
      not has_version_id? and not has_content_hash? ->
        :none

      has_version_id? and has_content_hash? and valid_version_id?(version_id) and
          valid_digest?(base_hash) ->
        {:ok,
         %{
           content_hash: base_hash,
           version_id: version_id
         }}

      true ->
        {:error, :resource_expected_base_authority_invalid}
    end
  end

  defp accepted_expected_base_matches?(%{version_id: nil} = expected, mutation) do
    case Repo.get(CanonicalVersion, mutation.expected_base_version_id) do
      %CanonicalVersion{} = base ->
        legacy_transition_base?(base) and
          secure_digest_match?(expected.content_hash, mutation.expected_base_content_hash)

      nil ->
        false
    end
  end

  defp accepted_expected_base_matches?(expected, mutation) do
    expected.version_id == mutation.expected_base_version_id and
      secure_digest_match?(expected.content_hash, mutation.expected_base_content_hash)
  end

  defp current_expected_base_matches?(%{version_id: nil} = expected, base, current_hash) do
    legacy_transition_base?(base) and secure_digest_match?(expected.content_hash, current_hash)
  end

  defp current_expected_base_matches?(expected, base, current_hash) do
    expected.version_id == base.id and secure_digest_match?(expected.content_hash, current_hash)
  end

  defp legacy_transition_base?(%CanonicalVersion{} = base) do
    base.provenance_coverage_state == :legacy_unattributed and is_nil(base.mutation_id) and
      is_nil(base.legacy_event_claim_digest) and is_nil(base.legacy_intent_digest)
  end

  defp validate_current_document_hash(
         spec,
         tenant_id,
         payload,
         target_document_id,
         base,
         expected_hash
       ) do
    adapter = spec.adapter()
    codec = spec.codec()

    with {:ok, document} <-
           resolve_update_target(spec, tenant_id, payload, target_document_id),
         current_hash <-
           codec.content_hash(%{
             document_type: spec.document_type(),
             payload: adapter.effective_payload(base.payload, document)
           }),
         true <- secure_digest_match?(expected_hash, current_hash) do
      :ok
    else
      false -> {:error, :resource_expected_document_mismatch}
      {:error, _reason} = error -> error
    end
  end

  defp valid_digest?(digest), do: is_binary(digest) and byte_size(digest) == 64

  defp valid_version_id?(nil), do: true

  defp valid_version_id?(version_id) when is_binary(version_id),
    do: match?({:ok, _uuid}, Ecto.UUID.cast(version_id))

  defp valid_version_id?(_version_id), do: false

  defp secure_digest_match?(left, right)
       when is_binary(left) and is_binary(right) and byte_size(left) == byte_size(right),
       do: Plug.Crypto.secure_compare(left, right)

  defp secure_digest_match?(_left, _right), do: false

  defp resolve_update_target(spec, tenant_id, payload, target_document_id) do
    codec = spec.codec()
    adapter = spec.adapter()
    locator = codec.target_locator!(payload)
    target = adapter.get_document(tenant_id, target_document_id)
    located = adapter.locate_document(tenant_id, locator)

    case {target, located} do
      {nil, _located} -> {:error, :resource_update_target_missing}
      {_target, nil} -> {:error, :resource_update_locator_missing}
      {%{id: id} = document, %{id: id}} -> {:ok, document}
      {%{}, %{}} -> {:error, :resource_update_target_mismatch}
    end
  end

  # Legacy-enabled resources deliberately authenticate their complete stored graph here.
  # None is active yet; activation must profile this fail-closed read before opening ingress.
  @doc "Returns the current canonical head or an explicit transition/integrity error."
  @spec current_version(module(), Ecto.UUID.t(), Ecto.UUID.t()) ::
          {:ok, struct()} | {:error, term()}
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def current_version(spec, tenant_id, document_id) do
    resource =
      Enum.find(GlMutationRegistry.resources(), &(&1.id == spec.resource_id()))

    canonical = spec.document_type()

    legacy =
      if resource do
        Map.get(resource, :provenance_legacy_document_types, [])
      else
        []
      end

    if legacy == [] do
      CanonicalVersion
      |> where(
        [version],
        version.tenant_id == ^tenant_id and version.document_id == ^document_id and
          version.document_type == ^canonical and version.latest == true
      )
      |> Repo.one()
      |> case do
        nil -> {:error, :resource_head_missing}
        version -> {:ok, version}
      end
    else
      case StoredIntegrity.current_head(tenant_id, document_id, [canonical | legacy]) do
        {:ok, %{version: %{document_type: ^canonical} = version}} ->
          {:ok, version}

        {:ok, %{document_type: legacy_type}} ->
          {:error, {:resource_document_type_transition_required, legacy_type, canonical}}

        {:error, :stored_history_missing} ->
          {:error, :resource_head_missing}

        {:error, _reason} ->
          {:error, :resource_head_integrity_invalid}
      end
    end
  end
end
