# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Test.ContractFixture do
  @moduledoc false
  @behaviour Backfill.Connectors.Contract

  alias Backfill.Connectors.{Descriptor, Error, Page, PreparedStream, Stream}

  @impl true
  def descriptor do
    %Descriptor{
      key: "contract_fixture",
      name: "Contract fixture",
      provider: "contract_fixture",
      package: "contract_fixture",
      version: "1.0.0",
      host_requirement: "~> 0.1",
      canonical_types: ["bank_account", "bank_transaction"],
      streams: [%Stream{key: "transactions", label: "Transactions"}],
      settings_schema: %{
        "type" => "object",
        "properties" => %{"account" => %{"type" => "string", "minLength" => 1}},
        "required" => ["account"],
        "additionalProperties" => false
      },
      currency_capabilities: %{
        "currencies" => %{"mode" => "pass_through"},
        "amountUnit" => "major",
        "taxInclusivity" => "not_applicable",
        "settlementCurrency" => "not_available",
        "fxRates" => "not_available",
        "countryRestrictions" => %{"mode" => "provider"}
      }
    }
  end

  @impl true
  def validate_settings(%{"account" => "unsupported"}),
    do: {:error, %Error{kind: :invalid_config, message: "Unsupported source account"}}

  def validate_settings(%{"account" => "throws"}), do: throw("secret-provider-detail")
  def validate_settings(%{"account" => "malformed"}), do: {:ok, "secret-provider-detail"}

  def validate_settings(_settings), do: :ok

  @impl true
  def test_connection(_context), do: {:ok, %{}}

  @impl true
  def prepare_stream(context, _stream),
    do: {:ok, %PreparedStream{partition: %{"account" => context.settings["account"]}}}

  @impl true
  def fetch_page(_context, _stream, _prepared, checkpoint),
    do: {:ok, %Page{records: [], next_checkpoint: checkpoint, done?: true}}

  @impl true
  def normalize(_record, _settings, _context), do: {:skip, "fixture_ignored"}
end
