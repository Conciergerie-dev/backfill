# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.Provenance.ContractCodec do
  @moduledoc false

  alias Backfill.Provenance.Digest

  @behaviour Backfill.Provenance.ResourceCodec

  @id "test.provenance_resource"

  @impl true
  def id, do: @id

  @impl true
  def retained_versions, do: [1]

  @impl true
  def replayable_versions, do: []

  @impl true
  def authenticated_versions, do: []

  @impl true
  def version(_action, _dependencies), do: 1

  @impl true
  def version(action, dependencies, nil), do: version(action, dependencies)

  def version(_action, _dependencies, _source_evidence) do
    raise ArgumentError, "test resource source evidence is not supported"
  end

  @impl true
  def content_hash_version, do: 1

  @impl true
  def normalize_payload(payload) do
    Map.update(payload, "source_id", nil, fn
      nil -> nil
      id -> id |> String.trim() |> String.downcase()
    end)
  end

  @impl true
  def target_locator!(%{"source_system" => system, "source_id" => id} = payload)
      when system not in [nil, ""] and id not in [nil, ""] do
    %{
      "connection_id" => Map.get(payload, "connection_id"),
      "source_id" => id,
      "source_system" => system
    }
  end

  def target_locator!(_payload), do: raise(ArgumentError, "test resource locator invalid")

  @impl true
  def content_hash(%{canonical_content_hash: hash}) when is_binary(hash), do: hash

  def content_hash(%{document_type: @id, payload: payload}),
    do: Digest.component("test-resource-canonical-content", payload)

  @impl true
  def build!(payload, base, opts) do
    %{
      "base" => base,
      "codec" => @id,
      "codec_version" => 1,
      "input_payload" => Keyword.get(opts, :input_payload, payload),
      "payload" => payload,
      "runtime_dependencies" => Keyword.get(opts, :runtime_dependencies),
      "semantic_action" => opts |> Keyword.get(:semantic_action) |> encode_action()
    }
  end

  @impl true
  def retry_command!(1, %{"codec" => @id, "codec_version" => 1} = command, input) do
    Map.put(command, "input_payload", input)
  end

  def retry_command!(_version, _command, _input),
    do: raise(ArgumentError, "test resource codec unsupported")

  @impl true
  def classify(%{"codec" => @id, "codec_version" => 1, "payload" => payload})
      when is_map(payload),
      do: {:replayable, nil}

  def classify(_command), do: {:unsupported, "test_resource_command_unsupported"}

  @impl true
  def read_set(locator, base, command) do
    %{
      "document_head" =>
        base &&
          %{
            "content_hash" => content_hash(base),
            "document_id" => base.document_id,
            "version_id" => base.id
          },
      "runtime_dependencies" => command["runtime_dependencies"],
      "target_locator" => locator
    }
  end

  @impl true
  def write_set(command, _base), do: %{"payload" => command["payload"]}

  defp encode_action(nil), do: nil
  defp encode_action(action), do: Atom.to_string(action)
end
