# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Test.BankConnector do
  @moduledoc false
  @behaviour Backfill.Connectors.Contract

  alias Backfill.Connectors.{
    Context,
    Descriptor,
    Error,
    Item,
    Page,
    PreparedStream,
    Stream
  }

  @impl true
  def descriptor do
    %Descriptor{
      key: "native_boundary_bank",
      provider: "native_boundary_provider",
      name: "Native boundary fixture",
      package: "native_boundary_fixture",
      version: "0.1.0",
      host_requirement: "~> 0.1",
      currency_capabilities: %{
        "currencies" => %{"mode" => "pass_through"},
        "amountUnit" => "major",
        "taxInclusivity" => "not_applicable",
        "settlementCurrency" => "not_available",
        "fxRates" => "not_available",
        "countryRestrictions" => %{"mode" => "provider"}
      },
      http_origins: ["https://native-bank.example"],
      canonical_types: ~w(bank_account bank_transaction),
      capabilities: [:poll, :discover_options],
      settings_schema: %{
        "type" => "object",
        "additionalProperties" => false,
        "properties" => %{
          "account_id" => %{"type" => "string"},
          "scenario" => %{"type" => "string"}
        }
      },
      streams: [
        %Stream{key: "bank_transactions", label: "Bank transactions", default_enabled?: true}
      ]
    }
  end

  @impl true
  def test_connection(%{settings: %{"scenario" => "setup_error"}}),
    do:
      {:error,
       %Error{
         kind: :auth,
         message: "secret-token-do-not-persist",
         details: %{token: "secret-token-do-not-persist"}
       }}

  def test_connection(%{settings: %{"scenario" => "setup_invalid"}}), do: {:ok, ["invalid"]}
  def test_connection(_context), do: {:ok, %{"connected" => true}}

  @impl true
  def discover_options(%{settings: %{"scenario" => "setup_error"}} = context, _setting, _query),
    do: test_connection(context)

  def discover_options(%{settings: %{"scenario" => "setup_invalid"}}, _setting, _query),
    do:
      {:ok,
       [
         %{
           id: %{"invalid" => "id"},
           label: "Valid label",
           credentials: "secret-token-do-not-persist"
         }
       ]}

  def discover_options(%{settings: %{"scenario" => "setup_extra"}}, _setting, _query),
    do:
      {:ok,
       [%{id: "credit-1", label: "Credit account", credentials: "secret-token-do-not-persist"}]}

  def discover_options(%{settings: %{"scenario" => "setup_oversized"}}, _setting, _query),
    do: {:ok, List.duplicate(%{id: "one", label: "One"}, 101)}

  def discover_options(_context, "account_id", _query),
    do: {:ok, [%{id: "credit-1", label: "Credit account"}]}

  @impl true
  def prepare_stream(_context, %Stream{key: "bank_transactions"}) do
    {:ok, %PreparedStream{partition: %{"accounts" => ["credit-1"]}}}
  end

  @impl true
  def fetch_page(
        %{settings: %{"scenario" => "worker_fixture"}},
        %Stream{key: "bank_transactions"},
        _prepared,
        _checkpoint
      ) do
    {:ok,
     %Page{
       records: [
         %{
           "document_type" => "bank_account",
           "source_id" => "worker-account",
           "payload" => %{
             "name" => "Worker fixture",
             "institution_name" => "Fixture Bank",
             "account_type" => "credit_card",
             "currency" => "USD"
           }
         }
       ],
       next_checkpoint: "worker-complete",
       done?: true
     }}
  end

  def fetch_page(
        %{settings: %{"scenario" => "worker_throttled"}},
        %Stream{key: "bank_transactions"},
        _prepared,
        _checkpoint
      ) do
    {:error,
     %Error{kind: :throttled, message: "Fixture provider throttled", retry_after_ms: 90_000}}
  end

  def fetch_page(context, %Stream{key: "bank_transactions"}, _prepared, checkpoint) do
    case Context.request(context, %{
           url: "https://native-bank.example/pages",
           params: %{"after" => checkpoint}
         }) do
      {:ok, %{body: %{"callback_error" => message}}} ->
        {:error, %Error{kind: :auth, message: message, details: %{"raw" => message}}}

      {:ok, %{body: %{"malformed_callback" => true}}} ->
        {:ok, :invalid}

      {:ok, %{body: %{"checkpoint_kind" => kind} = body}} ->
        checkpoint =
          case kind do
            "atom_keys" -> %{cursor: "two"}
            "date_struct" -> ~D[2026-09-30]
            "tuple" -> {"cursor", "two"}
          end

        {:ok, %Page{records: body["records"], next_checkpoint: checkpoint, done?: true}}

      {:ok, %{body: body}} ->
        {:ok, %Page{records: body["records"], next_checkpoint: body["next"], done?: body["done"]}}

      {:error, error} ->
        {:error, error}
    end
  end

  @impl true
  def normalize(%{"skip" => reason, "skip_evidence_kind" => kind}, _settings, _mapping) do
    evidence =
      case kind do
        "atom_keys" -> %{source_id: "skipped-1"}
        "date_struct" -> %{"observed_at" => ~D[2026-09-30]}
        "tuple" -> %{"source_id" => {"transaction", "skipped-1"}}
        "list" -> ["skipped-1"]
      end

    {:skip, reason, evidence}
  end

  def normalize(%{"skip" => reason, "skip_evidence" => evidence}, _settings, _mapping),
    do: {:skip, reason, evidence}

  def normalize(%{"skip" => reason}, _settings, _mapping), do: {:skip, reason}
  def normalize(%{"malformed_normalization" => true}, _settings, _mapping), do: :invalid

  def normalize(record, _settings, _mapping) do
    references =
      case record["bank_account_source_id"] do
        nil -> %{}
        source_id -> %{"bank_account_id" => {"bank_account", source_id}}
      end

    payload =
      case record["float_field"] do
        nil -> record["payload"]
        field -> Map.put(record["payload"], field, 12.34)
      end

    {:ok,
     [
       %Item{
         document_type: record["document_type"],
         source_id: record["source_id"],
         payload: payload,
         references: references,
         evidence: %{"provider_request" => "fixture-request"}
       }
     ]}
  end
end
