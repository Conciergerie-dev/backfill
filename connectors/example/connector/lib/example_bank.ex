# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule ExampleBank do
  @moduledoc """
  A separately packaged connector for a synthetic provider.

  Provider data arrives through the host HTTP facade. This package knows no host
  resources, workers, database tables, or durable checkpoint implementation.
  """
  @behaviour Backfill.Connectors.Contract

  alias Backfill.Connectors.{Context, Descriptor, Error, Item, Page, PreparedStream, Stream}

  @impl true
  def descriptor do
    %Descriptor{
      key: "example_bank",
      provider: "example_bank",
      name: "Example Bank",
      package: "example_bank",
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
      http_origins: ["https://example-bank.invalid"],
      canonical_types: ["bank_account", "bank_transaction"],
      settings_schema: %{
        "type" => "object",
        "required" => ["account_id"],
        "additionalProperties" => false,
        "properties" => %{"account_id" => %{"type" => "string", "minLength" => 1}}
      },
      streams: [%Stream{key: "transactions", label: "Transactions"}]
    }
  end

  @impl true
  def test_connection(context) do
    case Context.request(context, %{url: "https://example-bank.invalid/status"}) do
      {:ok, %{status: 200}} -> {:ok, %{"connected" => true}}
      {:error, error} -> {:error, error}
      _ -> {:error, %Error{kind: :transient, message: "Example provider unavailable"}}
    end
  end

  @impl true
  def prepare_stream(context, %Stream{key: "transactions"}) do
    {:ok, %PreparedStream{partition: %{"account_id" => context.settings["account_id"]}}}
  end

  @impl true
  def fetch_page(context, %Stream{key: "transactions"}, _prepared, checkpoint) do
    request = %{
      url: "https://example-bank.invalid/pages",
      params: %{"account_id" => context.settings["account_id"], "after" => checkpoint}
    }

    case Context.request(context, request) do
      {:ok, %{status: 200, body: body}} ->
        {:ok,
         %Page{
           records: body["records"],
           next_checkpoint: body["next_checkpoint"],
           done?: body["done"]
         }}

      {:error, error} ->
        {:error, error}

      _ ->
        {:error, %Error{kind: :transient, message: "Example provider unavailable"}}
    end
  end

  @impl true
  def normalize(%{"kind" => "account"} = record, _settings, _context) do
    {:ok,
     [
       %Item{
         document_type: "bank_account",
         source_id: record["id"],
         payload: %{
           "name" => record["name"],
           "institution_name" => "Example Bank",
           "account_type" => "credit_card",
           "currency" => record["currency"]
         }
       }
     ]}
  end

  def normalize(%{"kind" => "transaction"} = record, _settings, _context) do
    {:ok,
     [
       %Item{
         document_type: "bank_transaction",
         source_id: record["id"],
         payload: %{
           "amount" => record["amount"],
           "currency" => record["currency"],
           "posted_at" => record["posted_at"],
           "description" => record["description"],
           "transaction_type" => "credit_card_charge"
         },
         references: %{"bank_account_id" => {"bank_account", record["account_id"]}}
       }
     ]}
  end

  def normalize(%{"kind" => "pending"}, _settings, _context), do: {:skip, "not_posted"}

  def normalize(_record, _settings, _context) do
    {:error, %Error{kind: :invalid_payload, message: "Unknown example record type"}}
  end
end
