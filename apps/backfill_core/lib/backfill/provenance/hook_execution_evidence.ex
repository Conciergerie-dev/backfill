# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.HookExecutionEvidence do
  @moduledoc """
  Validates the dependency evidence authenticated by financial command codecs.

  Native writes attest an empty hook selection under the native-only policy.
  Existing commands retain their original digest-bound evidence. This module
  validates that data without loading or executing extension code.

  The evidence contains only stable identities and bounded digests. Hook source,
  SDK arguments, entity rows, hook return values, and intercepted observation
  effects are never copied into the mutation command.
  """

  alias Backfill.Provenance.{Digest, GlMutationRegistry}

  @schema_version 1
  @max_dependencies 128
  @digest_pattern ~r/\A[0-9a-f]{64}\z/

  @identity_fields ~w(
    async compiled_source_digest condition_digest event extension_id extension_key hook_id mode
    order priority script_digest script_path version version_digest version_id
  )

  @recorded_handlers MapSet.new([
                       "Entity.get",
                       "Entity.query",
                       "Entity.exists",
                       "Entity.count",
                       "Crypto.hmac",
                       "Crypto.hmacBase64",
                       "Crypto.hmacBase64WithBase64Key",
                       "Crypto.hash",
                       "Crypto.timingSafeEqual",
                       "Dates.isTimeZone",
                       "Dates.localDate",
                       "Dates.businessDate",
                       "Log.write"
                     ])

  @intercepted_handler_names [
    "Entity.get",
    "Entity.create",
    "Entity.update",
    "Entity.delete",
    "Entity.action",
    "Ingest.plan",
    "Ingest.canonical",
    "Ingest.batch",
    "Http.request",
    "Secrets.set",
    "Secrets.delete",
    "Sync.setCheckpoint",
    "Sync.schedule",
    "CustomFields.entity.set",
    "CustomFields.entity.setAll",
    "CustomFields.entity.delete",
    "CustomFields.line.set",
    "CustomFields.line.setAll",
    "CustomFields.line.setMany",
    "CustomFields.line.delete"
  ]

  def authenticates_stored?(command, read_set, command_codec_version \\ nil)

  def authenticates_stored?(command, read_set, command_codec_version)
      when is_map(command) and is_map(read_set) do
    case Map.fetch(command, "hook_execution") do
      {:ok, evidence} ->
        evidence == Map.get(read_set, "hook_execution") and valid_evidence?(evidence)

      :error ->
        not authenticated_resource_codec?(command, command_codec_version)
    end
  rescue
    _error -> false
  end

  def authenticates_stored?(_command, _read_set, _command_codec_version), do: false

  def valid_evidence?(
        %{
          "schema_version" => @schema_version,
          "selection" => selection,
          "selection_digest" => selection_digest,
          "executions" => executions
        } = evidence
      )
      when is_map(selection) and is_binary(selection_digest) and is_list(executions) do
    selection_digest == Digest.component("hook-selection", selection) and
      valid_execution_or_rejection?(
        selection,
        executions,
        Map.get(evidence, "not_executed_reason")
      )
  rescue
    _error -> false
  end

  def valid_evidence?(_evidence), do: false

  defp valid_execution_set?(
         %{"hooks" => selected_hooks} = selection,
         executions
       )
       when is_list(selected_hooks) do
    selected_ids = Enum.map(selected_hooks, &Map.get(&1, "hook_id"))
    executed_ids = Enum.map(executions, &Map.get(&1, "hook_id"))

    valid_selection?(selection) and selected_ids == executed_ids and
      selected_hooks
      |> Enum.zip(executions)
      |> Enum.all?(fn {selected, execution} ->
        Map.take(execution, @identity_fields) == selected and valid_execution?(execution)
      end)
  end

  defp valid_execution_set?(_selection, _executions), do: false

  defp valid_execution_or_rejection?(selection, executions, nil),
    do: valid_execution_set?(selection, executions)

  defp valid_execution_or_rejection?(selection, [], reason)
       when is_binary(reason) and reason != "",
       do: valid_selection?(selection)

  defp valid_execution_or_rejection?(_selection, _executions, _reason), do: false

  defp valid_selection?(%{
         "action_type" => action_type,
         "entity_type" => entity_type,
         "event" => "before_save",
         "execution_surface" => execution_surface,
         "hooks" => hooks,
         "schema_version" => @schema_version
       })
       when action_type in ~w(create update) and is_binary(entity_type) and entity_type != "" and
              execution_surface in ~w(before_save not_hook_capable) and is_list(hooks) do
    orders = Enum.map(hooks, &Map.get(&1, "order"))
    expected_orders = if hooks == [], do: [], else: Enum.to_list(1..length(hooks))

    (execution_surface == "before_save" or hooks == []) and
      orders == expected_orders and Enum.all?(hooks, &valid_selected_identity?/1)
  end

  defp valid_selection?(_selection), do: false

  defp valid_selected_identity?(identity) do
    Map.keys(identity) |> Enum.sort() == Enum.sort(@identity_fields) and valid_identity?(identity)
  end

  defp valid_identity?(identity) do
    valid_fields?(
      identity,
      ~w(compiled_source_digest condition_digest script_digest version_digest),
      &valid_digest?/1
    ) and
      valid_fields?(
        identity,
        ~w(extension_id hook_id version_id),
        &valid_uuid?/1
      ) and
      valid_fields?(
        identity,
        ~w(extension_key script_path),
        &valid_text?/1
      ) and valid_identity_attributes?(identity)
  end

  defp valid_execution?(execution) do
    dependencies = Map.get(execution, "dependencies")
    mode = Map.get(execution, "mode")

    valid_identity?(execution) and
      valid_dependency_set?(dependencies, mode, execution["dependencies_digest"]) and
      valid_execution_outcome?(execution, mode)
  end

  defp valid_fields?(identity, fields, validator) do
    Enum.all?(fields, fn field -> validator.(Map.get(identity, field)) end)
  end

  defp valid_uuid?(value), do: match?({:ok, _uuid}, Ecto.UUID.cast(value))

  defp valid_text?(value), do: is_binary(value) and value != ""

  defp valid_identity_attributes?(%{
         "async" => async,
         "event" => "before_save",
         "mode" => mode,
         "order" => order,
         "priority" => priority,
         "version" => version
       })
       when mode in ~w(live observation) and is_integer(order) and order > 0 and
              is_integer(priority) and is_integer(version) and version > 0 and is_boolean(async),
       do: true

  defp valid_identity_attributes?(_identity), do: false

  defp valid_dependency_set?(dependencies, mode, dependencies_digest)
       when is_list(dependencies) and length(dependencies) <= @max_dependencies do
    dependencies_digest == Digest.component("hook-dependencies", dependencies) and
      dependencies
      |> Enum.with_index(1)
      |> Enum.all?(fn {dependency, sequence} ->
        dependency["sequence"] == sequence and valid_dependency?(dependency, mode)
      end)
  end

  defp valid_dependency_set?(_dependencies, _mode, _dependencies_digest), do: false

  defp valid_execution_outcome?(
         %{
           "intercepted_effects_digest" => intercepted_effects_digest,
           "result_digest" => result_digest,
           "status" => "ok"
         },
         mode
       ) do
    valid_digest?(result_digest) and valid_digest?(intercepted_effects_digest) and
      valid_intercepted_effects?(mode, intercepted_effects_digest)
  end

  defp valid_execution_outcome?(_execution, _mode), do: false

  defp valid_dependency?(
         %{
           "arguments_digest" => arguments_digest,
           "handler" => handler,
           "result_digest" => result_digest,
           "status" => "ok"
         } = dependency,
         mode
       ) do
    not Map.has_key?(dependency, "error_digest") and valid_handler?(handler, mode) and
      valid_digest?(arguments_digest) and valid_digest?(result_digest)
  end

  defp valid_dependency?(
         %{
           "arguments_digest" => arguments_digest,
           "error_digest" => error_digest,
           "handler" => handler,
           "status" => "error"
         } = dependency,
         mode
       ) do
    not Map.has_key?(dependency, "result_digest") and valid_handler?(handler, mode) and
      valid_digest?(arguments_digest) and valid_digest?(error_digest)
  end

  defp valid_dependency?(_dependency, _mode), do: false

  defp valid_handler?(handler, "live"),
    do: MapSet.member?(@recorded_handlers, handler)

  defp valid_handler?(handler, "observation") do
    MapSet.member?(@recorded_handlers, handler) or
      handler in @intercepted_handler_names
  end

  defp valid_handler?(_handler, _mode), do: false

  defp valid_intercepted_effects?("live", digest),
    do: digest == Digest.component("hook-intercepted-effects", [])

  defp valid_intercepted_effects?("observation", _digest), do: true

  defp valid_intercepted_effects?(_mode, _digest), do: false

  defp valid_digest?(value), do: is_binary(value) and value =~ @digest_pattern

  defp authenticated_resource_codec?(
         %{"codec" => codec},
         command_codec_version
       )
       when is_binary(codec) and is_integer(command_codec_version) do
    case GlMutationRegistry.fetch_provenance_codec(codec) do
      {:ok, codec} -> command_codec_version in codec.authenticated_versions()
      {:error, :command_codec_not_registered} -> false
    end
  end

  defp authenticated_resource_codec?(_command, _command_codec_version), do: false
end
