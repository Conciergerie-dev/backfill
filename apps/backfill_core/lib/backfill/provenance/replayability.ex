# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Replayability do
  @moduledoc """
  Fail-closed replayability classification for versioned mutation commands.

  The foundation intentionally registers no replay codec. Captured commands are
  therefore `unsupported` until a document-type-specific codec can validate its
  field paths, stable `line_key` identities, operations, and dependency sets.
  This prevents an arbitrary map from being mislabeled as safe to replay.
  """

  alias Backfill.Provenance.{DocumentTypeTransitionCodec, GlMutationRegistry}

  @document_type_transition_codec DocumentTypeTransitionCodec.id()
  @document_type_transition_versions DocumentTypeTransitionCodec.retained_versions()

  @type classification ::
          {:replayable, nil}
          | {:conflict_required, String.t()}
          | {:unsupported, String.t()}

  @doc "Classifies a command through the registered versioned codec."
  @spec classify(pos_integer(), map()) :: classification()
  def classify(
        codec_version,
        %{"codec" => codec_id, "codec_version" => codec_version} = command
      )
      when codec_id == @document_type_transition_codec and
             codec_version in @document_type_transition_versions do
    DocumentTypeTransitionCodec.classify(command)
  end

  def classify(
        codec_version,
        %{
          "codec" => codec_id,
          "codec_version" => command_codec_version
        } = command
      )
      when is_integer(codec_version) and is_binary(codec_id) do
    with true <- codec_version == command_codec_version,
         {:ok, codec} <- GlMutationRegistry.fetch_provenance_codec(codec_id),
         true <- codec_version in codec.replayable_versions() do
      codec.classify(command)
    else
      false -> {:unsupported, "command_codec_not_registered"}
      {:error, :command_codec_not_registered} -> {:unsupported, "command_codec_not_registered"}
    end
  end

  def classify(_codec_version, _command), do: {:unsupported, "command_codec_not_registered"}

  @doc "Checks that a persisted declaration matches the fail-closed classifier."
  @spec validate(pos_integer(), map(), atom(), String.t() | nil) ::
          :ok | {:error, String.t()}
  def validate(codec_version, command, declared, reason) do
    {classification, expected_reason} = classify(codec_version, command)

    if classification == declared and expected_reason == reason do
      :ok
    else
      {:error,
       "declared replayability #{inspect(declared)} does not match " <>
         "#{inspect(classification)} (#{inspect(expected_reason)})"}
    end
  end
end
