# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Test.QontoStubConnector do
  @moduledoc false
  @behaviour Backfill.Connectors.Contract

  alias Backfill.Connectors.{Context, Descriptor, Error, Stream}

  @origin "https://thirdparty.qonto.com"

  @impl true
  def descriptor do
    %Descriptor{
      key: "qonto",
      provider: "qonto",
      name: "Qonto stub",
      package: "qonto_stub",
      version: "0.1.0",
      host_requirement: "~> 0.1",
      auth: :api_token,
      auth_header: :raw,
      secret_names: ["api_token"],
      currency_capabilities: %{
        "currencies" => %{"mode" => "pass_through"},
        "amountUnit" => "major",
        "taxInclusivity" => "not_applicable",
        "settlementCurrency" => "not_available",
        "fxRates" => "not_available",
        "countryRestrictions" => %{"mode" => "provider"}
      },
      http_origins: [@origin],
      canonical_types: ~w(bank_account bank_transaction),
      capabilities: [:poll],
      settings_schema: %{
        "type" => "object",
        "additionalProperties" => false,
        "properties" => %{}
      },
      streams: [
        %Stream{key: "bank_transactions", label: "Bank transactions", default_enabled?: true}
      ]
    }
  end

  @impl true
  def test_connection(_context), do: {:ok, %{"connected" => true}}

  @impl true
  def prepare_stream(_context, _definition),
    do: {:error, %Error{kind: :unsupported, message: "stub"}}

  @impl true
  def fetch_page(_context, _definition, _prepared, _checkpoint),
    do: {:error, %Error{kind: :unsupported, message: "stub"}}

  @impl true
  def normalize(_record, _settings, _context),
    do: {:error, %Error{kind: :unsupported, message: "stub"}}

  def attachments(context, source_id) do
    url = "#{@origin}/v2/transactions/#{source_id}/attachments"

    case Context.request(context, %{url: url, params: %{}}) do
      {:ok, %{status: status, body: %{"attachments" => items}}}
      when status in 200..299 and is_list(items) ->
        {:ok, Enum.map(items, &parse_attachment/1)}

      {:error, %Error{} = error} ->
        {:error, error}

      _other ->
        {:error, %Error{kind: :invalid_payload, message: "Invalid attachment list"}}
    end
  end

  defp parse_attachment(item) do
    %{
      id: item["id"],
      file_name: item["file_name"],
      content_type: item["file_content_type"],
      url: item["url"]
    }
  end
end
