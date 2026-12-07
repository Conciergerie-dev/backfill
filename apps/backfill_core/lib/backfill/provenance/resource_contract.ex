# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.ResourceContract do
  @moduledoc """
  Minimal fail-closed validation for one registered resource writer binding.
  """

  alias Backfill.Provenance.{
    ResourceAdapter,
    ResourceCodec,
    ResourceReactor,
    ResourceSpec,
    ResourceWriterStep
  }

  @doc "Validates callback presence, exact resource identity, and the reactor writer-step binding."
  @spec validate_spec(module()) :: :ok | {:error, term()}
  def validate_spec(spec) when is_atom(spec) do
    with :ok <- validate_callbacks(spec, ResourceSpec),
         {:ok, codec} <- callback_module(spec, :codec),
         {:ok, adapter} <- callback_module(spec, :adapter),
         {:ok, writer} <- callback_module(spec, :writer),
         :ok <- validate_callbacks(codec, ResourceCodec),
         :ok <- validate_callbacks(adapter, ResourceAdapter),
         {:module, ^writer} <- Code.ensure_loaded(writer),
         true <- function_exported?(writer, :persist, 7),
         true <- function_exported?(writer, :finalize_group, 2),
         :ok <- validate_identity(spec, codec, adapter),
         :ok <- validate_reactor_binding(spec) do
      :ok
    else
      false -> {:error, {:invalid_resource_writer, spec}}
      {:error, reason} when is_atom(reason) -> {:error, {:module_not_loaded, spec, reason}}
      {:error, _reason} = error -> error
    end
  end

  def validate_spec(spec), do: {:error, {:invalid_resource_spec, spec}}

  @doc "Returns missing callbacks for a behavior or a controlled module-load error."
  @spec validate_callbacks(module(), module()) :: :ok | {:error, term()}
  def validate_callbacks(module, behaviour) when is_atom(module) and is_atom(behaviour) do
    with {:module, ^module} <- Code.ensure_loaded(module),
         {:module, ^behaviour} <- Code.ensure_loaded(behaviour) do
      missing =
        behaviour.behaviour_info(:callbacks)
        |> Enum.reject(fn {name, arity} -> function_exported?(module, name, arity) end)

      if missing == [] do
        :ok
      else
        {:error, {:missing_callbacks, module, behaviour, Enum.sort(missing)}}
      end
    else
      {:error, reason} -> {:error, {:module_not_loaded, module, reason}}
    end
  end

  def validate_callbacks(module, behaviour),
    do: {:error, {:invalid_contract_module, module, behaviour}}

  defp callback_module(spec, callback) do
    case apply(spec, callback, []) do
      module when is_atom(module) -> {:ok, module}
      value -> {:error, {:invalid_callback_module, spec, callback, value}}
    end
  end

  defp validate_identity(spec, codec, adapter) do
    document_type = spec.document_type()
    event_scope = spec.event_scope()

    cond do
      not is_binary(document_type) or document_type == "" ->
        {:error, {:invalid_document_type, spec, document_type}}

      not is_binary(event_scope) or String.trim(event_scope) == "" ->
        {:error, {:invalid_event_scope, spec, event_scope}}

      codec.id() != document_type ->
        {:error, {:codec_document_type_mismatch, spec, document_type, codec.id()}}

      adapter.document_type() != document_type ->
        {:error, {:adapter_document_type_mismatch, spec, document_type, adapter.document_type()}}

      adapter.resource() != spec.resource() ->
        {:error, {:adapter_resource_mismatch, spec, spec.resource(), adapter.resource()}}

      true ->
        :ok
    end
  end

  defp validate_reactor_binding(spec) do
    reactor = spec.reactor()
    entrypoint = spec.reactor_entrypoint()

    with {:module, ^reactor} <- Code.ensure_loaded(reactor),
         :ok <- validate_callbacks(reactor, ResourceReactor),
         %{step: step, module: ResourceWriterStep, function: function, arguments: arguments}
         when is_atom(step) and is_atom(function) and is_map(arguments) <- entrypoint,
         true <- function_exported?(reactor, :__resource_writer_step__, 0),
         ^entrypoint <- reactor.__resource_writer_step__(),
         {:module, ResourceWriterStep} <- Code.ensure_loaded(ResourceWriterStep),
         true <- function_exported?(ResourceWriterStep, function, 3),
         {:ok, reactor_struct} <- Reactor.Info.to_struct(reactor),
         ^step <- reactor_struct.return,
         %Reactor.Step{
           impl: {ResourceWriterStep, options},
           arguments: compiled_arguments,
           guards: [],
           transform: nil
         } <-
           Enum.find(reactor_struct.steps, &(&1.name == step)),
         ^spec <- Keyword.get(options, :spec),
         :ok <- validate_reactor_arguments(compiled_arguments, arguments) do
      :ok
    else
      _invalid -> {:error, {:invalid_reactor_writer_binding, spec, reactor, entrypoint}}
    end
  end

  defp validate_reactor_arguments(compiled, expected) do
    actual =
      Enum.reduce_while(compiled, %{}, fn
        %Reactor.Argument{name: name, source: source, transform: nil}, acc ->
          case reactor_argument_source(source) do
            {:ok, normalized} -> {:cont, Map.put(acc, name, normalized)}
            :error -> {:halt, :error}
          end

        _argument, _acc ->
          {:halt, :error}
      end)

    if actual == expected and length(compiled) == map_size(expected), do: :ok, else: :error
  end

  defp reactor_argument_source(%Reactor.Template.Input{name: name, sub_path: []}),
    do: {:ok, {:input, name}}

  defp reactor_argument_source(%Reactor.Template.Result{name: name, sub_path: []}),
    do: {:ok, {:result, name}}

  defp reactor_argument_source(_source), do: :error
end
