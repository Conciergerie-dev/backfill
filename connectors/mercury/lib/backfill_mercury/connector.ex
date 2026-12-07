# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillMercury.Connector do
  @moduledoc """
  Native Mercury IO credit-account and transaction imports.

  This package only uses Backfill's connector contract. The host supplies bounded,
  authenticated HTTP and owns source identity, persistence and checkpoint commits.
  Checking and savings accounts remain outside this connector's import scope.
  """
  @behaviour Backfill.Connectors.Contract

  alias Backfill.Connectors.{Context, Descriptor, Error, Page, PreparedStream, Stream}
  alias BackfillMercury.CreditAccounts
  alias BackfillMercury.Normalization

  @api "https://api.mercury.com/api/v1"
  @page_budget 1000

  @impl true
  def descriptor do
    %Descriptor{
      key: "mercury",
      provider: "mercury",
      name: "Mercury",
      package: "backfill_mercury",
      version: "0.1.0",
      host_requirement: "~> 0.1",
      auth: :api_token,
      secret_names: ["api_token"],
      http_origins: ["https://api.mercury.com"],
      canonical_types: ["bank_account", "bank_transaction"],
      capabilities: [:poll, :discover_options],
      currency_capabilities: %{
        "currencies" => %{"mode" => "pass_through"},
        "amountUnit" => "major",
        "taxInclusivity" => "not_applicable",
        "settlementCurrency" => "not_available",
        "fxRates" => "not_available",
        "countryRestrictions" => %{"mode" => "provider"}
      },
      settings_schema: %{
        "type" => "object",
        "additionalProperties" => false,
        "properties" => %{
          "account_ids" => %{
            "type" => "string",
            "title" => "Mercury credit accounts",
            "description" =>
              "Comma-separated credit-account IDs. Leave blank to import all Mercury IO credit accounts.",
            "x-options" => true,
            "x-multi" => true
          },
          "card_ids" => %{
            "type" => "string",
            "title" => "Mercury card IDs",
            "description" => "Optional comma-separated card IDs. Leave blank to import all cards."
          },
          "import_start_date" => %{
            "type" => "string",
            "x-input" => "date",
            "title" => "Import start date"
          }
        }
      },
      streams: [
        %Stream{key: "credit_accounts", label: "Credit accounts", schedule: "0 3 * * *"},
        %Stream{
          key: "bank_transactions",
          label: "Bank transactions",
          schedule: "0 */6 * * *",
          default_enabled?: true
        }
      ]
    }
  end

  @impl true
  def validate_settings(settings) do
    case settings["import_start_date"] do
      empty when empty in [nil, ""] -> :ok
      value when is_binary(value) -> validate_start_date(value)
      _invalid -> invalid(:invalid_config, "Mercury import start date must be a date.")
    end
  end

  @impl true
  def test_connection(context) do
    with {:ok, accounts} <- get_records(context, "/accounts", "accounts", %{"limit" => 1}),
         {:ok, credit_accounts} <- get_records(context, "/credit", "accounts") do
      {:ok,
       %{
         "provider" => "mercury",
         "connectionId" => context.connection_id,
         "accountCount" => length(accounts),
         "creditAccountCount" => length(credit_accounts)
       }}
    end
  end

  @impl true
  def discover_options(context, "account_ids", _query) do
    with {:ok, accounts} <- get_records(context, "/credit", "accounts") do
      {:ok,
       Enum.map(accounts, fn account ->
         %{id: account["id"], label: Normalization.account_name(account)}
       end)}
    end
  end

  def discover_options(_context, _setting, _query),
    do: invalid(:unsupported, "Mercury only supports credit-account discovery.")

  @impl true
  def prepare_stream(context, %Stream{key: key})
      when key in ~w(credit_accounts bank_transactions) do
    with :ok <- validate_settings(context.settings),
         {:ok, accounts} <- get_records(context, "/credit", "accounts") do
      requested = CreditAccounts.string_list(context.settings["account_ids"])
      selected = if requested == [], do: Enum.map(accounts, & &1["id"]), else: requested
      selected_accounts = Enum.filter(accounts, &(&1["id"] in selected))
      cards = CreditAccounts.string_list(context.settings["card_ids"])
      start = context.settings["import_start_date"]
      start = if start in [nil, ""], do: nil, else: start

      partition =
        if key == "bank_transactions",
          do: %{
            "accountIds" => Enum.sort(selected),
            "cardIds" => Enum.sort(cards),
            "postedStart" => start
          }

      if length(selected_accounts) >= @page_budget do
        invalid(:invalid_config, "Select fewer than 1000 Mercury credit accounts per connection.")
      else
        {:ok,
         %PreparedStream{
           partition: partition,
           context: %{
             "accounts" => selected_accounts,
             "aliases" => CreditAccounts.aliases(accounts),
             "selected_ids" => selected,
             "card_ids" => cards,
             "posted_start" => start,
             "balance_as_of" => DateTime.utc_now() |> DateTime.to_iso8601()
           }
         }}
      end
    end
  end

  def prepare_stream(_context, _stream),
    do: invalid(:unsupported, "Unknown Mercury import stream.")

  @impl true
  def fetch_page(_context, %Stream{key: "credit_accounts"}, prepared, checkpoint) do
    accounts = prepared.context["accounts"]
    last = List.last(accounts)

    {:ok,
     %Page{
       records: wrap_records(accounts, "credit_account"),
       next_checkpoint: if(last, do: %{"cursorValue" => last["id"]}, else: checkpoint),
       done?: true
     }}
  end

  def fetch_page(context, %Stream{key: "bank_transactions"}, prepared, checkpoint) do
    accounts = prepared.context["accounts"]
    limit = @page_budget - length(accounts)

    with {:ok, cursor} <- cursor_value(checkpoint),
         {:ok, body} <-
           get(context, "/transactions", %{
             "limit" => limit,
             "order" => "asc",
             "start_after" => cursor,
             "postedStart" => prepared.context["posted_start"],
             "cardId" => prepared.context["card_ids"]
           }),
         {:ok, transactions} <- records(body, "transactions"),
         {:ok, next, more?} <- next_checkpoint(body, transactions, checkpoint, cursor, limit) do
      {:ok,
       %Page{
         records:
           wrap_records(accounts, "credit_account") ++ wrap_records(transactions, "transaction"),
         next_checkpoint: next,
         done?: not more?
       }}
    end
  end

  def fetch_page(_context, _stream, _prepared, _checkpoint),
    do: invalid(:unsupported, "Unknown Mercury import stream.")

  @impl true
  def normalize(record, settings, context), do: Normalization.normalize(record, settings, context)

  defp get_records(context, path, key, params \\ %{}) do
    with {:ok, body} <- get(context, path, params), do: records(body, key)
  end

  defp get(context, path, params) do
    params = Map.reject(params, fn {_key, value} -> value in [nil, []] end)

    case Context.request(context, %{url: @api <> path, params: params}) do
      {:ok, %{status: status, body: body}} when status in 200..299 and is_map(body) -> {:ok, body}
      {:error, %Error{} = error} -> {:error, error}
      _response -> invalid(:invalid_payload, "Mercury returned an invalid response.")
    end
  end

  defp records(body, key) do
    case body[key] do
      records when is_list(records) ->
        if Enum.all?(records, &(is_map(&1) and is_binary(&1["id"]) and &1["id"] != "")),
          do: {:ok, records},
          else: invalid(:invalid_payload, "Mercury returned a record without source identity.")

      _invalid ->
        invalid(:invalid_payload, "Mercury response is missing its record list.")
    end
  end

  defp cursor_value(nil), do: {:ok, nil}

  defp cursor_value(%{"cursorValue" => cursor}) when is_binary(cursor) or is_nil(cursor),
    do: {:ok, cursor}

  defp cursor_value(_checkpoint),
    do: invalid(:invalid_config, "Unsupported Mercury checkpoint format.")

  defp next_checkpoint(body, transactions, previous, cursor, requested_limit) do
    {next, more?} = pagination(body, length(transactions), requested_limit)

    last =
      case List.last(transactions) do
        nil -> cursor
        record -> record["id"]
      end

    proposed = next || last

    if more? and proposed in [nil, cursor] do
      invalid(:invalid_payload, "Mercury pagination did not advance.")
    else
      checkpoint =
        case {transactions, next} do
          {[], nil} -> previous
          _advanced -> %{"cursorValue" => proposed}
        end

      {:ok, checkpoint, more?}
    end
  end

  defp pagination(body, count, requested_limit) do
    page = body["page"] || %{}
    next = page["nextPage"]
    next = if is_binary(next) and next != "", do: next

    limit =
      Enum.find([page["limit"], body["limit"], requested_limit], &(is_integer(&1) and &1 > 0))

    more? =
      next != nil or body["hasMore"] == true or page["hasMore"] == true or
        count >= limit

    {next, more?}
  end

  defp wrap_records(records, type),
    do: Enum.map(records, &%{"mercury_record_type" => type, "record" => &1})

  defp validate_start_date(value) do
    case Date.from_iso8601(value) do
      {:ok, _date} -> :ok
      _invalid -> invalid(:invalid_config, "Mercury import start date must be an ISO date.")
    end
  end

  defp invalid(kind, message), do: {:error, %Error{kind: kind, message: message}}
end
