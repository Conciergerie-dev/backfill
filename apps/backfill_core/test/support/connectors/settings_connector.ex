# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Test.SettingsConnector do
  @moduledoc false
  @behaviour Backfill.Connectors.Contract

  alias Backfill.Test.BankConnector

  @impl true
  def descriptor do
    %{
      BankConnector.descriptor()
      | key: "native_settings_bank",
        provider: "native_settings_provider",
        name: "Native settings fixture",
        package: "native_settings_fixture",
        auth: :api_token,
        secret_names: ["api_token"],
        settings_schema: %{
          "type" => "object",
          "additionalProperties" => false,
          "properties" => %{
            "account_ids" => %{"type" => "string"},
            "import_start_date" => %{"type" => "string", "format" => "date"}
          }
        }
    }
  end

  @impl true
  defdelegate test_connection(context), to: BankConnector
  @impl true
  defdelegate discover_options(context, setting, query), to: BankConnector
  @impl true
  defdelegate prepare_stream(context, stream), to: BankConnector
  @impl true
  defdelegate fetch_page(context, stream, prepared, checkpoint), to: BankConnector
  @impl true
  defdelegate normalize(record, settings, mapping), to: BankConnector
end
