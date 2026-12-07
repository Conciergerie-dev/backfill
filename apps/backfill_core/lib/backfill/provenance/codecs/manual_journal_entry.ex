# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Codecs.ManualJournalEntry do
  @moduledoc """
  Authenticated command codec for manually authored JournalEntries.

  This codec deliberately excludes policy and pipeline journal production. A
  manual command addresses one journal by its source locator and every line by
  `line_ref`; line position, account code, memo, amount, and chronology are not
  identity or causation evidence.
  """

  alias Backfill.Provenance.{CanonicalContent, Digest, HookExecutionEvidence}

  @behaviour Backfill.Provenance.ResourceCodec

  @codec "finance.manual_journal_entry"
  @create_version 1
  @update_version 2
  @lifecycle_version 3
  @source_create_version 4
  @actions [:post, :update_memo, :delete_draft, :reverse]
  @locator_fields ~w(source_id source_system connection_id)

  @impl true
  def id, do: @codec

  @impl true
  def retained_versions,
    do: [@create_version, @update_version, @lifecycle_version, @source_create_version]

  @impl true
  def replayable_versions, do: retained_versions()

  @impl true
  def authenticated_versions, do: retained_versions()

  @impl true
  def content_hash_version, do: CanonicalContent.version()

  @doc "Returns lifecycle actions owned by the authenticated manual command root."
  def semantic_actions, do: @actions

  @impl true
  def version(action, dependencies), do: version(action, dependencies, nil)

  @impl true
  def version(nil, dependencies, nil) when is_map(dependencies) do
    case get_in(dependencies, ["hook_execution", "selection", "action_type"]) do
      "create" -> @create_version
      "update" -> @update_version
      _other -> raise ArgumentError, "manual journal hook evidence is required"
    end
  end

  def version(nil, dependencies, %{"kind" => "inbox_bank_statement_transaction"})
      when is_map(dependencies),
      do: @source_create_version

  def version(action, dependencies, nil) when action in @actions and is_map(dependencies),
    do: @lifecycle_version

  def version(_action, _dependencies, _source_evidence) do
    raise ArgumentError, "manual journal command evidence is unsupported"
  end

  @impl true
  def normalize_payload(payload) when is_map(payload) do
    payload
    |> stringify()
    |> Map.update("lines", [], fn lines ->
      lines
      |> List.wrap()
      |> Enum.map(&stringify/1)
      |> Enum.sort_by(&{&1["line_number"] || 0, &1["line_ref"] || ""})
    end)
    |> Map.put_new("dimensions", %{})
    |> Map.put_new("metadata", %{})
  end

  @impl true
  def target_locator!(payload) when is_map(payload) do
    payload = normalize_payload(payload)
    document_id = payload["id"]
    source_system = payload["source_system"]
    source_id = payload["source_id"]

    cond do
      source_system not in [nil, ""] and source_id not in [nil, ""] ->
        %{
          "connection_id" => payload["connection_id"],
          "source_id" => source_id,
          "source_system" => source_system
        }

      is_binary(document_id) and Ecto.UUID.cast(document_id) != :error ->
        %{"document_id" => document_id}

      true ->
        raise ArgumentError,
              "manual journal command requires a source locator or existing document id"
    end
  end

  @impl true
  def content_hash(%{canonical_content_hash: hash}) when is_binary(hash), do: hash

  def content_hash(%{document_type: document_type, payload: payload}) do
    CanonicalContent.hash(document_type, normalize_payload(payload))
  end

  @impl true
  def build!(payload, base_payload \\ nil, opts \\ []) when is_map(payload) do
    dependencies = Keyword.fetch!(opts, :runtime_dependencies)
    semantic_action = Keyword.get(opts, :semantic_action)
    source_evidence = Keyword.get(opts, :source_evidence)
    codec_version = version(semantic_action, dependencies, source_evidence)

    command = %{
      "codec" => @codec,
      "codec_version" => codec_version,
      "operation" => operation(semantic_action, base_payload),
      "input_payload" => normalize_payload(Keyword.get(opts, :input_payload, payload)),
      "payload" => normalize_payload(payload),
      "base_line_identity" => line_identity(base_payload),
      "hook_execution" => dependencies["hook_execution"],
      "entity_reads" => dependencies["entity_reads"],
      "lifecycle_read" => dependencies["lifecycle_read"],
      "period_read" => dependencies["period_read"],
      "dependency_digest" => dependencies["dependency_digest"]
    }

    command =
      if semantic_action,
        do: Map.put(command, "semantic_action", Atom.to_string(semantic_action)),
        else: command

    command =
      if source_evidence, do: Map.put(command, "source_evidence", source_evidence), else: command

    case classify(command) do
      {:replayable, _state} -> command
      {:conflict_required, reason} -> raise ArgumentError, reason
      {:unsupported, reason} -> raise ArgumentError, reason
    end
  end

  @impl true
  def retry_command!(codec_version, %{"codec" => @codec} = command, input_payload)
      when codec_version in [
             @create_version,
             @update_version,
             @lifecycle_version,
             @source_create_version
           ] do
    candidate = Map.put(command, "input_payload", normalize_payload(input_payload))

    case classify(candidate) do
      {:replayable, _state} -> candidate
      {:conflict_required, reason} -> raise ArgumentError, reason
      {:unsupported, reason} -> raise ArgumentError, reason
    end
  end

  def retry_command!(codec_version, _command, _input_payload) do
    raise ArgumentError, "manual journal command codec version #{codec_version} is not retained"
  end

  @impl true
  # Schema classification is deliberately fail-closed across all retained codec versions.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def classify(
        %{
          "codec" => @codec,
          "codec_version" => codec_version,
          "operation" => operation,
          "input_payload" => input,
          "payload" => payload,
          "base_line_identity" => base_identity,
          "hook_execution" => hooks,
          "entity_reads" => entity_reads,
          "lifecycle_read" => lifecycle,
          "period_read" => period,
          "dependency_digest" => dependency_digest
        } = command
      )
      when codec_version in [
             @create_version,
             @update_version,
             @lifecycle_version,
             @source_create_version
           ] and is_binary(operation) and is_map(input) and is_map(payload) and
             is_list(base_identity) and is_map(hooks) and is_map(entity_reads) and
             is_map(lifecycle) and is_map(period) and is_binary(dependency_digest) do
    dependencies = %{
      "entity_reads" => entity_reads,
      "hook_execution" => hooks,
      "lifecycle_read" => lifecycle,
      "period_read" => period
    }

    with true <-
           dependency_digest == Digest.component("manual-journal-dependencies", dependencies),
         true <- HookExecutionEvidence.valid_evidence?(hooks),
         :ok <- validate_shape(command),
         :ok <- validate_payload(input),
         :ok <- validate_payload(payload),
         :ok <- validate_source_evidence(command) do
      {:replayable, nil}
    else
      false -> {:conflict_required, "manual_journal_dependency_verification_required"}
      {:error, reason} -> {:conflict_required, reason}
    end
  end

  def classify(_command), do: {:unsupported, "manual_journal_command_schema_unsupported"}

  @impl true
  def read_set(target_locator, head, command \\ %{}) do
    %{
      "target_locator" => target_locator,
      "document_head" =>
        if(head,
          do: %{
            "document_id" => head.document_id,
            "version_id" => head.id,
            "version_sequence" => head.version_sequence,
            "content_hash" => content_hash(head)
          },
          else: nil
        ),
      "hook_execution" => command["hook_execution"],
      "entity_reads" => command["entity_reads"],
      "lifecycle_read" => command["lifecycle_read"],
      "period_read" => command["period_read"],
      "source_evidence" => command["source_evidence"]
    }
  end

  @impl true
  def write_set(%{"payload" => payload} = command, base_payload \\ nil) do
    current = normalize_payload(payload)
    base = normalize_payload(base_payload || %{})

    %{
      "operation" => command["operation"],
      "semantic_action" => command["semantic_action"],
      "header_before" => Map.drop(base, ["lines" | @locator_fields]),
      "header_after" => Map.drop(current, ["lines" | @locator_fields]),
      "lines_before" => line_map(base),
      "lines_after" => line_map(current),
      "derived_effects" => derived_effects(command, current)
    }
  end

  defp validate_shape(command) do
    shape = {
      command["codec_version"],
      command["operation"],
      command["semantic_action"],
      get_in(command, ["hook_execution", "selection", "action_type"]),
      get_in(command, ["hook_execution", "selection", "execution_surface"]),
      Map.get(command, "source_evidence")
    }

    case shape do
      {@create_version, "create", nil, "create", "before_save", nil} ->
        :ok

      {@source_create_version, "create", nil, "create", "before_save",
       %{"kind" => "inbox_bank_statement_transaction"}} ->
        :ok

      {@update_version, "replace", nil, "update", "before_save", nil} ->
        :ok

      {@lifecycle_version, operation, action, "update", "not_hook_capable", nil}
      when action in ~w(post update_memo delete_draft reverse) and
             operation in ~w(patch correct tombstone) ->
        :ok

      _other ->
        {:error, "manual_journal_command_schema_unsupported"}
    end
  end

  defp validate_payload(payload) do
    lines = Map.get(payload, "lines", [])

    with true <- is_list(lines) and length(lines) >= 2,
         true <- Enum.all?(lines, &is_map/1),
         :ok <- validate_line_identity(lines),
         :ok <- validate_account_authority(lines),
         :ok <- validate_balance(lines) do
      :ok
    else
      false -> {:error, "manual_journal_lines_invalid"}
      {:error, _reason} = error -> error
    end
  end

  defp validate_line_identity(lines) do
    refs = Enum.map(lines, & &1["line_ref"])

    cond do
      Enum.any?(refs, &(&1 in [nil, ""])) -> {:error, "manual_journal_line_ref_required"}
      length(refs) != length(Enum.uniq(refs)) -> {:error, "manual_journal_line_ref_duplicate"}
      true -> :ok
    end
  end

  defp validate_account_authority(lines) do
    valid? =
      Enum.all?(lines, fn line ->
        account_id = line["account_id"]
        is_binary(account_id) and Ecto.UUID.cast(account_id) != :error
      end)

    if valid?, do: :ok, else: {:error, "manual_journal_account_id_required"}
  end

  # Debit/credit validation stays explicit because each invalid amount shape fails differently.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp validate_balance(lines) do
    result =
      Enum.reduce_while(lines, {Decimal.new(0), Decimal.new(0)}, fn line, {debits, credits} ->
        debit = decimal(line["debit_amount"])
        credit = decimal(line["credit_amount"])

        cond do
          is_nil(debit) and is_nil(credit) ->
            {:halt, :invalid}

          debit && credit && Decimal.positive?(debit) && Decimal.positive?(credit) ->
            {:halt, :invalid}

          (not is_nil(debit) and Decimal.negative?(debit)) or
              (not is_nil(credit) and Decimal.negative?(credit)) ->
            {:halt, :invalid}

          true ->
            {:cont, {Decimal.add(debits, debit || 0), Decimal.add(credits, credit || 0)}}
        end
      end)

    case result do
      {debits, credits} ->
        if Decimal.positive?(debits) and Decimal.equal?(debits, credits),
          do: :ok,
          else: {:error, "manual_journal_unbalanced"}

      :invalid ->
        {:error, "manual_journal_line_amount_invalid"}
    end
  rescue
    _error -> {:error, "manual_journal_line_amount_invalid"}
  end

  defp validate_source_evidence(%{"codec_version" => @source_create_version} = command) do
    case command["source_evidence"] do
      %{
        "kind" => "inbox_bank_statement_transaction",
        "schema_version" => 1,
        "task_id" => task_id,
        "transaction_index" => index,
        "source_digest" => digest
      }
      when is_binary(task_id) and is_integer(index) and index >= 0 and is_binary(digest) ->
        :ok

      _other ->
        {:error, "manual_journal_source_evidence_invalid"}
    end
  end

  defp validate_source_evidence(%{"source_evidence" => _evidence}),
    do: {:error, "manual_journal_source_evidence_not_allowed"}

  defp validate_source_evidence(_command), do: :ok

  defp operation(nil, nil), do: "create"
  defp operation(nil, _base_payload), do: "replace"
  defp operation(:post, _base_payload), do: "patch"
  defp operation(:update_memo, _base_payload), do: "correct"
  defp operation(:delete_draft, _base_payload), do: "tombstone"
  defp operation(:reverse, _base_payload), do: "correct"

  defp line_identity(nil), do: []

  defp line_identity(payload) when is_map(payload) do
    payload
    |> normalize_payload()
    |> Map.get("lines", [])
    |> Enum.map(& &1["line_ref"])
    |> Enum.sort()
  end

  defp line_map(payload) do
    payload
    |> Map.get("lines", [])
    |> Map.new(&{&1["line_ref"], &1})
  end

  defp derived_effects(%{"semantic_action" => "reverse"}, payload) do
    case get_in(payload, ["metadata", "manual_reversal"]) do
      %{"reversal_entry_id" => id} = reversal when is_binary(id) ->
        [
          %{
            "effect" => "create_reversal_journal_entry",
            "journal_entry_id" => id,
            "reciprocal_original_id" => payload["id"],
            "source_evidence" => reversal
          },
          %{
            "effect" => "mark_original_reversed",
            "journal_entry_id" => payload["id"],
            "reciprocal_reversal_id" => id
          }
        ]

      _other ->
        []
    end
  end

  defp derived_effects(_command, _payload), do: []

  defp decimal(nil), do: nil
  defp decimal(""), do: nil
  defp decimal(%Decimal{} = value), do: value
  defp decimal(value) when is_integer(value), do: Decimal.new(value)
  defp decimal(value) when is_float(value), do: Decimal.from_float(value)
  defp decimal(value) when is_binary(value), do: Decimal.new(value)

  defp stringify(%Decimal{} = value), do: Decimal.to_string(value, :normal)
  defp stringify(%Date{} = value), do: Date.to_iso8601(value)
  defp stringify(%DateTime{} = value), do: DateTime.to_iso8601(value)
  defp stringify(%_{} = value), do: value |> Map.from_struct() |> stringify()

  defp stringify(value) when is_map(value) do
    Map.new(value, fn {key, nested} -> {to_string(key), stringify(nested)} end)
  end

  defp stringify(value) when is_list(value), do: Enum.map(value, &stringify/1)

  defp stringify(value) when is_atom(value) and value not in [nil, true, false],
    do: Atom.to_string(value)

  defp stringify(value), do: value
end
