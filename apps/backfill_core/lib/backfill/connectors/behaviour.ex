# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Behaviour do
  @moduledoc """
  Core behaviour for all connectors. Defines identity, authentication, and
  available workflows.
  """

  @doc """
  Returns the unique identifier for this connector (e.g., "stripe", "shopify").
  """
  @callback name() :: String.t()

  @doc """
  Returns the version of this connector implementation.
  """
  @callback version() :: String.t()

  @doc """
  Returns a list of supported inbound event types (e.g., ["invoice.paid", "charge.succeeded"]).
  """
  @callback supported_inbound_events() :: [String.t()]

  @doc """
  Authenticates a request context using the connector's specific method (OAuth, API Key, etc).
  """
  @callback authenticate(map()) :: {:ok, map()} | {:error, term()}

  @doc """
  Returns a list of inbound workflow modules provided by this connector.
  """
  @callback inbound_workflows() :: [module()]

  @doc """
  Returns a list of outbound workflow modules provided by this connector.
  """
  @callback outbound_workflows() :: [module()]

  @doc """
  Returns a list of HTTP headers that should be redacted in logs (e.g. ["stripe-signature"]).
  """
  @callback sensitive_headers() :: [String.t()]

  @doc """
  Fetches a document from the source system by document type and source ID.
  Used for reprocessing documents to get fresh data from the source.

  Returns the raw source data in the connector's native format.
  """
  @callback fetch_document(
              document_type :: String.t(),
              source_id :: String.t(),
              api_key :: String.t()
            ) ::
              {:ok, map()} | {:error, term()}

  @optional_callbacks outbound_workflows: 0, sensitive_headers: 0, fetch_document: 3
end
