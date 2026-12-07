# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.DocumentTypeTransition do
  @moduledoc """
  Append-only authenticated transition from reviewed legacy document types.

  A transition never updates historical version or mutation identity. It appends
  either one mutation-linked canonical successor version or an explicit no-op
  occurrence when the exact head is already canonical.
  """

  import Ecto.Query

  alias Backfill.Provenance.{
    CanonicalContent,
    Digest,
    DocumentTypeTransitionCodec,
    GlMutationRegistry,
    MutationContext,
    MutationEnvelope,
    MutationEventContext,
    StoredIntegrity
  }

  alias Backfill.Repo

  alias Backfill.Resources.{
    CanonicalMutation,
    CanonicalVersion,
    DocumentLine,
    LedgerMutationGroup
  }

  alias Backfill.TenantContext

  @event_discriminator "document-type-transition"

  @type result :: %{
          document: struct(),
          version: CanonicalVersion.t(),
          mutation_group: LedgerMutationGroup.t(),
          mutation: CanonicalMutation.t(),
          outcome: :version_created | :no_op
        }

  @doc "Transitions a legacy bill in the applying payment or credit's mutation group."
  def transition_vendor_bill_child(context, actor, root_id, bill_id) do
    event_key =
      "#{context.idempotency_key}:vendor_bill:#{bill_id}:document-type-transition"

    with {:ok, event} <-
           event_context(
             context,
             bill_id,
             "vendor_bill",
             event_key,
             causation_mutation_id: root_id,
             root_mutation_id: root_id
           ),
         {:ok, _transition} <-
           transition(
             %{id: context.tenant_id},
             bill_id,
             "vendor_bill",
             context,
             event,
             actor: actor,
             finalize_group?: false
           ),
         {:ok, %{version: head}} <-
           StoredIntegrity.current_head(
             context.tenant_id,
             bill_id,
             ["finance.vendor_bill", "vendor_bill"]
           ) do
      {:ok, head}
    end
  end

  @doc "Builds an exact-base transition event while preserving accepted retry identity."
  @spec event_context(
          MutationContext.t(),
          Ecto.UUID.t(),
          String.t(),
          String.t(),
          keyword()
        ) :: {:ok, MutationEventContext.t()} | {:error, term()}
  def event_context(context, document_id, alias_type, event_key, opts \\ [])

  def event_context(
        %MutationContext{} = context,
        document_id,
        alias_type,
        event_key,
        opts
      )
      when is_binary(document_id) and is_binary(alias_type) and is_binary(event_key) and
             is_list(opts) do
    with {:ok, transition} <- GlMutationRegistry.fetch_document_type_transition(alias_type) do
      with_tenant(context.tenant_id, fn ->
        build_event_context(context, document_id, transition, event_key, opts)
      end)
    end
  rescue
    error in ArgumentError ->
      {:error, {:invalid_document_type_transition, Exception.message(error)}}
  end

  def event_context(_context, _document_id, _alias_type, _event_key, _opts),
    do: {:error, :document_type_transition_event_invalid}

  @doc "Commits or identically retries one authenticated structural transition."
  @spec transition(
          map(),
          Ecto.UUID.t(),
          String.t(),
          MutationContext.t(),
          MutationEventContext.t(),
          keyword()
        ) :: {:ok, result()} | {:error, term()}
  def transition(tenant, document_id, alias_type, context, event, opts \\ [])

  def transition(
        tenant,
        document_id,
        alias_type,
        %MutationContext{} = context,
        %MutationEventContext{} = event,
        opts
      )
      when is_map(tenant) and is_binary(document_id) and is_binary(alias_type) do
    opts =
      Keyword.put_new(
        opts,
        :finalize_group?,
        MutationContext.single_command?(context)
      )

    actor = Keyword.get(opts, :actor)

    with {:ok, transition} <- GlMutationRegistry.fetch_document_type_transition(alias_type),
         true <- tenant.id == context.tenant_id,
         :ok <- MutationContext.validate_actor(context, actor),
         :ok <- validate_event_scope(context, event) do
      execute_transition_transaction(
        tenant,
        document_id,
        transition,
        context,
        event,
        opts
      )
    else
      false -> {:error, :tenant_mismatch}
      {:error, _reason} = error -> error
    end
  rescue
    error in ArgumentError ->
      {:error, {:invalid_document_type_transition, Exception.message(error)}}
  end

  def transition(_tenant, _document_id, _alias_type, _context, _event, _opts),
    do: {:error, :document_type_transition_invalid}

  defp execute_transition_transaction(tenant, document_id, transition, context, event, opts) do
    Repo.transaction(fn ->
      Repo.put_tenant(to_string(context.tenant_id))

      case claim_group(context) do
        {:ok, group} ->
          tenant
          |> execute_claim(document_id, transition, context, event, group, opts)
          |> rollback_claim_error()

        {:error, reason} ->
          Repo.rollback(reason)
      end
    end)
    |> case do
      {:ok, {:ok, result}} -> {:ok, result}
      {:ok, {:rejected, reason}} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  defp rollback_claim_error({:error, reason}), do: Repo.rollback(reason)
  defp rollback_claim_error(result), do: result

  @doc "Authenticates a stored transition's deliberate base/result type boundary."
  @spec authenticates_version_types?(map(), map() | nil, map() | nil) :: boolean()
  # Each identity, type, hash, read, and write comparison is an independent fail-closed gate.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def authenticates_version_types?(mutation, base, result) do
    command = get(mutation, :command) || %{}

    case GlMutationRegistry.fetch_document_type_transition(command["from_document_type"]) do
      {:ok, transition} ->
        base_content_hash = base && StoredIntegrity.content_hash(base)

        expected_result_hash =
          base &&
            CanonicalContent.hash(
              transition.to_document_type,
              get(base, :payload)
            )

        expected_read_set =
          base &&
            DocumentTypeTransitionCodec.read_set(transition, %{
              id: get(base, :id),
              document_id: get(base, :document_id),
              document_type: get(base, :document_type),
              version_sequence: get(base, :version_sequence),
              payload_hash: get(base, :payload_hash),
              content_hash: base_content_hash,
              provenance_coverage_state: get(base, :provenance_coverage_state)
            })

        get(mutation, :operation) in [:document_type_transition, "document_type_transition"] and
          command["codec"] == DocumentTypeTransitionCodec.id() and
          command["codec_version"] == DocumentTypeTransitionCodec.version() and
          command["resource_id"] == Atom.to_string(transition.resource_id) and
          not is_nil(base) and
          command["document_id"] == get(base, :document_id) and
          command["to_document_type"] == transition.to_document_type and
          get(base, :document_type) == command["observed_document_type"] and
          get(base, :document_type) in [
            command["from_document_type"],
            command["to_document_type"]
          ] and
          get(mutation, :document_type) == command["to_document_type"] and
          (is_nil(result) or get(result, :document_type) == command["to_document_type"]) and
          command["expected_base_version_id"] == get(base, :id) and
          command["expected_base_content_hash"] == base_content_hash and
          get(mutation, :expected_base_content_hash) == base_content_hash and
          command["result_content_hash"] == expected_result_hash and
          (is_nil(result) or
             get(mutation, :result_content_hash) == expected_result_hash) and
          get(mutation, :read_set) == expected_read_set and
          get(mutation, :write_set) == DocumentTypeTransitionCodec.write_set(transition) and
          get(mutation, :target_locator) == %{
            "resource_id" => Atom.to_string(transition.resource_id),
            "document_id" => get(base, :document_id)
          }

      {:error, _reason} ->
        false
    end
  rescue
    ArgumentError -> false
  end

  defp build_event_context(context, document_id, transition, event_key, opts) do
    group_attrs = MutationContext.to_group_attributes(context)
    event_scope = event_scope(context)
    {_scope, event_key_hash} = Digest.idempotency(event_scope, event_key)
    group = find_group(context.tenant_id, group_attrs)
    existing = group && find_mutation(context.tenant_id, group.id, event_scope, event_key_hash)

    case existing do
      %CanonicalMutation{} = mutation ->
        with :ok <- validate_existing_identity(mutation, document_id, transition) do
          {:ok,
           MutationEventContext.new!(context,
             event_idempotency_scope: event_scope,
             event_idempotency_key: event_key,
             group_ordinal: mutation.group_ordinal,
             expected_base_version_id: mutation.expected_base_version_id,
             expected_base_content_hash: mutation.expected_base_content_hash,
             causation_mutation_id: mutation.causation_mutation_id,
             root_mutation_id: mutation.root_mutation_id,
             accepted_at: mutation.accepted_at
           )}
        end

      nil ->
        with :ok <- validate_group_request(group, group_attrs),
             {:ok, _document} <-
               fetch_document(transition.resource, context.tenant_id, document_id),
             {:ok, base} <-
               StoredIntegrity.current_head(
                 context.tenant_id,
                 document_id,
                 [transition.from_document_type, transition.to_document_type]
               ) do
          {:ok,
           MutationEventContext.new!(context,
             event_idempotency_scope: event_scope,
             event_idempotency_key: event_key,
             group_ordinal: next_group_ordinal(context.tenant_id, group),
             expected_base_version_id: base.id,
             expected_base_content_hash: base.content_hash,
             causation_mutation_id: Keyword.get(opts, :causation_mutation_id),
             root_mutation_id: Keyword.get(opts, :root_mutation_id),
             accepted_at: context.accepted_at
           )}
        end
    end
  end

  defp execute_claim(tenant, document_id, transition, context, event, group, opts) do
    {scope, key_hash} =
      Digest.idempotency(event.event_idempotency_scope, event.event_idempotency_key)

    case find_mutation(tenant.id, group.id, scope, key_hash) do
      %CanonicalMutation{} = mutation ->
        existing_result(tenant.id, document_id, transition, event, group, mutation)

      nil ->
        with :ok <- require_open_group(group),
             :ok <- require_next_ordinal(group, tenant.id, event.group_ordinal),
             :ok <- authenticate_causal_links(tenant.id, event),
             {:ok, document} <- fetch_document(transition.resource, tenant.id, document_id),
             :ok <- Repo.document_version_xact_lock(tenant.id, document_id),
             {:ok, head} <-
               StoredIntegrity.current_head(
                 tenant.id,
                 document_id,
                 [transition.from_document_type, transition.to_document_type]
               ),
             {:ok, base} <- authenticate_base(tenant.id, document_id, event) do
          persist_new_transition(
            document,
            transition,
            context,
            event,
            group,
            head,
            base,
            opts
          )
        else
          {:error, reason} -> Repo.rollback(reason)
        end
    end
  end

  defp persist_new_transition(
         document,
         transition,
         context,
         event,
         group,
         head,
         base,
         opts
       ) do
    result_hash = CanonicalContent.hash(transition.to_document_type, base.payload)

    command = DocumentTypeTransitionCodec.build!(transition, base, result_hash)

    cond do
      head.id != base.id or head.content_hash != base.content_hash ->
        mutation =
          transition_mutation_attrs(
            transition,
            context,
            event,
            group,
            base,
            command,
            %{
              document_sequence: next_document_sequence(context.tenant_id, base.document_id),
              outcome: :rejected,
              reason_code: "stale_expected_base"
            }
          )
          |> insert_mutation!()

        finalize_group_or_rollback(group, :failed, opts)

        {:rejected,
         {:stale_expected_base,
          %{
            mutation_id: mutation.id,
            expected_version_id: mutation.expected_base_version_id,
            expected_content_hash: mutation.expected_base_content_hash
          }}}

      base.document_type == transition.to_document_type ->
        mutation =
          transition_mutation_attrs(
            transition,
            context,
            event,
            group,
            base,
            command,
            %{
              document_sequence: next_document_sequence(context.tenant_id, base.document_id),
              outcome: :no_op
            }
          )
          |> insert_mutation!()

        finalized_group = finalize_group_or_rollback(group, :committed, opts)

        {:ok,
         %{
           document: document,
           version: base.version,
           mutation_group: finalized_group,
           mutation: mutation,
           outcome: :no_op
         }}

      base.document_type == transition.from_document_type ->
        mutation_id = Ecto.UUID.generate()
        version_id = Ecto.UUID.generate()

        mutation_attrs =
          transition_mutation_attrs(
            transition,
            context,
            event,
            group,
            base,
            command,
            %{
              id: mutation_id,
              document_sequence: next_document_sequence(context.tenant_id, base.document_id),
              outcome: :version_created,
              result_version_id: version_id,
              result_content_hash: result_hash
            }
          )

        with {:ok, version} <-
               persist_successor(base, transition, mutation_id, version_id, event.accepted_at),
             :ok <- clone_lines(base, version, opts),
             mutation <- insert_mutation!(mutation_attrs),
             :ok <- authenticate_result(version, mutation, base, transition) do
          finalized_group = finalize_group_or_rollback(group, :committed, opts)

          {:ok,
           %{
             document: document,
             version: version,
             mutation_group: finalized_group,
             mutation: mutation,
             outcome: :version_created
           }}
        else
          {:error, reason} -> Repo.rollback(reason)
        end

      true ->
        Repo.rollback(:document_type_transition_source_mismatch)
    end
  end

  defp existing_result(tenant_id, document_id, transition, event, group, mutation) do
    with :ok <- validate_existing_identity(mutation, document_id, transition),
         true <- mutation.group_ordinal == event.group_ordinal,
         true <- mutation.expected_base_version_id == event.expected_base_version_id,
         true <- mutation.expected_base_content_hash == event.expected_base_content_hash,
         {:ok, _head} <-
           StoredIntegrity.current_head(
             tenant_id,
             document_id,
             [transition.from_document_type, transition.to_document_type]
           ) do
      case mutation.outcome do
        :rejected ->
          {:rejected,
           {:stale_expected_base,
            %{
              mutation_id: mutation.id,
              expected_version_id: mutation.expected_base_version_id,
              expected_content_hash: mutation.expected_base_content_hash
            }}}

        outcome when outcome in [:version_created, :no_op] ->
          version_id = mutation.result_version_id || mutation.expected_base_version_id
          version = Repo.get!(CanonicalVersion, version_id)

          {:ok,
           %{
             document: transition.resource |> fetch_document!(tenant_id, document_id),
             version: version,
             mutation_group: group,
             mutation: mutation,
             outcome: outcome
           }}
      end
    else
      false -> Repo.rollback(:document_type_transition_idempotency_conflict)
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp transition_mutation_attrs(
         transition,
         context,
         event,
         group,
         base,
         command,
         outcome
       ) do
    target_locator = %{
      "resource_id" => Atom.to_string(transition.resource_id),
      "document_id" => base.document_id
    }

    %{
      id: Map.get(outcome, :id),
      tenant_id: context.tenant_id,
      schema_version: 1,
      mutation_group_id: group.id,
      group_ordinal: event.group_ordinal,
      document_type: transition.to_document_type,
      document_id: base.document_id,
      document_sequence: Map.fetch!(outcome, :document_sequence),
      target_locator: target_locator,
      operation: :document_type_transition,
      expected_base_version_id: base.id,
      expected_base_content_hash: base.content_hash,
      result_version_id: Map.get(outcome, :result_version_id),
      result_content_hash: Map.get(outcome, :result_content_hash),
      outcome: Map.fetch!(outcome, :outcome),
      reason_code: Map.get(outcome, :reason_code),
      causation_mutation_id: event.causation_mutation_id,
      root_mutation_id: event.root_mutation_id,
      command_codec_version: DocumentTypeTransitionCodec.version(),
      event_idempotency_scope: event.event_idempotency_scope,
      event_idempotency_key: event.event_idempotency_key,
      command: command,
      read_set: DocumentTypeTransitionCodec.read_set(transition, base),
      write_set: DocumentTypeTransitionCodec.write_set(transition),
      accepted_at: event.accepted_at
    }
    |> MutationEnvelope.build!()
  end

  defp persist_successor(base, transition, mutation_id, version_id, accepted_at) do
    now = DateTime.utc_now()

    {updated, _rows} =
      CanonicalVersion
      |> where(
        [version],
        version.tenant_id == ^base.tenant_id and version.id == ^base.id and
          version.latest == true
      )
      |> Repo.update_all(set: [latest: false, updated_at: now])

    if updated == 1 do
      attrs =
        base.version
        |> Map.from_struct()
        |> Map.take([
          :tenant_id,
          :document_id,
          :subtype,
          :currency,
          :total_amount,
          :document_date,
          :effective_date,
          :recorded_at,
          :payload_hash,
          :payload,
          :status,
          :document_status,
          :correction_reason
        ])
        |> Map.merge(%{
          id: version_id,
          document_type: transition.to_document_type,
          canonical_content_hash:
            CanonicalContent.hash(transition.to_document_type, base.payload),
          canonical_content_hash_version: CanonicalContent.version(),
          mutation_id: mutation_id,
          provenance_coverage_state: :covered,
          provenance_coverage_reason: nil,
          latest: true,
          parent_version_id: base.id,
          version_sequence: base.version_sequence + 1,
          version_type: :correction,
          superseded_by: nil,
          changes: %{
            "document_type" => %{
              "from" => transition.from_document_type,
              "to" => transition.to_document_type
            }
          },
          inserted_at: accepted_at,
          updated_at: now
        })

      case Repo.insert_all(CanonicalVersion, [attrs], returning: true) do
        {1, [version]} -> {:ok, version}
        _other -> {:error, :document_type_transition_version_insert_failed}
      end
    else
      {:error, :document_type_transition_head_changed}
    end
  end

  defp clone_lines(base, version, opts) do
    clone_fun = Keyword.get(opts, :clone_lines_fun, &clone_lines/2)
    clone_fun.(base, version)
  end

  defp clone_lines(base, version) do
    now = DateTime.utc_now()

    rows =
      DocumentLine
      |> where(
        [line],
        line.tenant_id == ^base.tenant_id and line.document_id == ^base.document_id and
          line.version_id == ^base.id
      )
      |> Repo.all()
      |> Enum.map(fn line ->
        line
        |> Map.from_struct()
        |> Map.take([
          :tenant_id,
          :document_id,
          :line_key,
          :line_number,
          :line_type,
          :description,
          :amount,
          :quantity,
          :dimensions
        ])
        |> Map.merge(%{
          id: Ecto.UUID.generate(),
          version_id: version.id,
          inserted_at: now,
          updated_at: now
        })
      end)

    case Repo.insert_all(DocumentLine, rows) do
      {count, _returned} when count == length(rows) -> :ok
      _other -> {:error, :document_type_transition_line_clone_failed}
    end
  end

  defp authenticate_result(version, mutation, base, transition) do
    if version.tenant_id == base.tenant_id and version.document_id == base.document_id and
         version.document_type == transition.to_document_type and
         version.parent_version_id == base.id and version.mutation_id == mutation.id and
         version.canonical_content_hash == mutation.result_content_hash and
         version.payload_hash == base.payload_hash and version.payload == base.payload do
      :ok
    else
      {:error, :document_type_transition_result_invalid}
    end
  end

  defp authenticate_base(tenant_id, document_id, event) do
    case Repo.get(CanonicalVersion, event.expected_base_version_id) do
      %CanonicalVersion{tenant_id: ^tenant_id, document_id: ^document_id} = version ->
        content_hash = StoredIntegrity.content_hash(version)

        if content_hash == event.expected_base_content_hash do
          {:ok,
           %{
             version: version,
             id: version.id,
             tenant_id: version.tenant_id,
             document_id: version.document_id,
             document_type: version.document_type,
             version_sequence: version.version_sequence,
             payload: version.payload,
             payload_hash: version.payload_hash,
             content_hash: content_hash,
             provenance_coverage_state: version.provenance_coverage_state
           }}
        else
          {:error, :expected_base_content_hash_mismatch}
        end

      _other ->
        {:error, :expected_base_reference_invalid}
    end
  end

  defp validate_existing_identity(mutation, document_id, transition) do
    command = mutation.command

    if mutation.document_id == document_id and
         mutation.document_type == transition.to_document_type and
         command["codec"] == DocumentTypeTransitionCodec.id() and
         command["resource_id"] == Atom.to_string(transition.resource_id) and
         command["document_id"] == document_id and
         command["from_document_type"] == transition.from_document_type and
         command["to_document_type"] == transition.to_document_type do
      :ok
    else
      {:error, :document_type_transition_idempotency_conflict}
    end
  end

  defp claim_group(context) do
    attrs = MutationContext.to_group_attributes(context)

    Repo.advisory_xact_lock(
      "ledger-mutation-group:#{context.tenant_id}",
      "#{attrs.idempotency_scope}:#{attrs.idempotency_key_hash}"
    )

    case find_group(context.tenant_id, attrs) do
      nil ->
        now = DateTime.utc_now()

        attrs
        |> Map.merge(%{status: :open, inserted_at: now, updated_at: now})
        |> then(&struct(LedgerMutationGroup, &1))
        |> Repo.insert()

      %LedgerMutationGroup{request_digest: digest} = group when digest == attrs.request_digest ->
        {:ok, group}

      %LedgerMutationGroup{} ->
        {:error, :group_idempotency_conflict}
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

  defp require_open_group(%LedgerMutationGroup{status: :open}), do: :ok
  defp require_open_group(_group), do: {:error, :mutation_group_finalized}

  defp require_next_ordinal(group, tenant_id, ordinal) do
    expected = next_group_ordinal(tenant_id, group)
    if ordinal == expected, do: :ok, else: {:error, {:group_ordinal_conflict, expected}}
  end

  defp next_group_ordinal(_tenant_id, nil), do: 1

  defp next_group_ordinal(tenant_id, group) do
    CanonicalMutation
    |> where(
      [mutation],
      mutation.tenant_id == ^tenant_id and mutation.mutation_group_id == ^group.id
    )
    |> select([mutation], fragment("COALESCE(MAX(?), 0)", mutation.group_ordinal))
    |> Repo.one()
    |> Kernel.+(1)
  end

  defp next_document_sequence(tenant_id, document_id) do
    CanonicalMutation
    |> where(
      [mutation],
      mutation.tenant_id == ^tenant_id and mutation.document_id == ^document_id
    )
    |> select([mutation], fragment("COALESCE(MAX(?), 0)", mutation.document_sequence))
    |> Repo.one()
    |> Kernel.+(1)
  end

  defp authenticate_causal_links(tenant_id, event) do
    [event.causation_mutation_id, event.root_mutation_id]
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.reduce_while(:ok, fn mutation_id, :ok ->
      case Repo.get(CanonicalMutation, mutation_id) do
        %CanonicalMutation{tenant_id: ^tenant_id} -> {:cont, :ok}
        _other -> {:halt, {:error, :invalid_causal_mutation}}
      end
    end)
  end

  defp maybe_finalize_group(group, status, opts) do
    if Keyword.get(opts, :finalize_group?, true) do
      now = DateTime.utc_now()

      LedgerMutationGroup
      |> where(
        [candidate],
        candidate.id == ^group.id and candidate.tenant_id == ^group.tenant_id and
          candidate.status == :open
      )
      |> Repo.update_all(set: [status: status, finalized_at: now, updated_at: now])
      |> case do
        {1, _rows} -> {:ok, Repo.get!(LedgerMutationGroup, group.id)}
        _other -> {:error, :mutation_group_finalization_failed}
      end
    else
      {:ok, group}
    end
  end

  defp finalize_group_or_rollback(group, status, opts) do
    case maybe_finalize_group(group, status, opts) do
      {:ok, finalized_group} -> finalized_group
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp insert_mutation!(attrs) do
    attrs
    |> then(&struct(CanonicalMutation, &1))
    |> Repo.insert!()
  end

  defp fetch_document(resource, tenant_id, document_id) do
    resource
    |> where([document], document.tenant_id == ^tenant_id and document.id == ^document_id)
    |> Repo.one()
    |> case do
      nil -> {:error, :document_type_transition_target_missing}
      document -> {:ok, document}
    end
  end

  defp fetch_document!(resource, tenant_id, document_id) do
    case fetch_document(resource, tenant_id, document_id) do
      {:ok, document} -> document
      {:error, reason} -> raise Ecto.NoResultsError, queryable: {resource, reason}
    end
  end

  defp validate_event_scope(context, event) do
    if event.event_idempotency_scope == event_scope(context),
      do: :ok,
      else: {:error, :document_type_transition_event_scope_mismatch}
  end

  defp event_scope(context), do: "#{context.idempotency_scope}:#{@event_discriminator}"

  defp with_tenant(tenant_id, fun) do
    TenantContext.with(tenant_id, fn ->
      Repo.with_tenant(tenant_id, fun)
    end)
  end

  defp get(value, key) when is_map(value) do
    case Map.fetch(value, key) do
      {:ok, result} -> result
      :error -> Map.get(value, Atom.to_string(key))
    end
  end
end
