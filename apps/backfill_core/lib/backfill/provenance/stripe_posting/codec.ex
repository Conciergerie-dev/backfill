# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.StripePosting.Codec do
  @moduledoc """
  Compile-time codec binding for one Stripe posting-source resource.

  Each caller supplies a fixed codec id and identity field. The resulting
  module is resource-specific; neither canonical payloads nor SDK options can
  choose a resource, writer, or target authority at runtime.
  """

  defmacro __using__(opts) do
    quote bind_quoted: [opts: opts] do
      @behaviour Backfill.Provenance.ResourceCodec
      @stripe_posting_codec_config Map.new(opts)

      alias Backfill.Provenance.CanonicalContent
      alias Backfill.Provenance.StripePosting.CodecSupport

      @impl true
      def id, do: @stripe_posting_codec_config.codec

      @impl true
      def retained_versions, do: [1, 2]

      @impl true
      def replayable_versions, do: retained_versions()

      @impl true
      def authenticated_versions, do: retained_versions()

      @impl true
      def version(action, dependencies),
        do: CodecSupport.version(@stripe_posting_codec_config, action, dependencies)

      @impl true
      def version(action, dependencies, source_evidence),
        do:
          CodecSupport.version(
            @stripe_posting_codec_config,
            action,
            dependencies,
            source_evidence
          )

      @impl true
      def content_hash_version, do: CanonicalContent.version()

      @impl true
      def normalize_payload(payload),
        do: CodecSupport.normalize_payload(@stripe_posting_codec_config, payload)

      @impl true
      def target_locator!(payload),
        do: CodecSupport.target_locator!(@stripe_posting_codec_config, payload)

      @impl true
      def content_hash(value),
        do: CodecSupport.content_hash(@stripe_posting_codec_config, value)

      @impl true
      def build!(payload, base_payload \\ nil, opts \\ []),
        do: CodecSupport.build!(@stripe_posting_codec_config, payload, base_payload, opts)

      @impl true
      def retry_command!(codec_version, command, input_payload),
        do:
          CodecSupport.retry_command!(
            @stripe_posting_codec_config,
            codec_version,
            command,
            input_payload
          )

      @impl true
      def classify(command),
        do: CodecSupport.classify(@stripe_posting_codec_config, command)

      @impl true
      def read_set(locator, head, command),
        do: CodecSupport.read_set(@stripe_posting_codec_config, locator, head, command)

      @impl true
      def write_set(command, base_payload),
        do: CodecSupport.write_set(@stripe_posting_codec_config, command, base_payload)
    end
  end
end
