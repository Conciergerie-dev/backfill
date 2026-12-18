# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillQonto.Connector do
  @moduledoc """
  Native Qonto bank-account and settled-transaction imports.

  Qonto expects its API key alone in `Authorization`, as
  `organization-slug:secret-key`: that whole string is the `api_token` secret.

  Transactions are read one account after the other, oldest settlement first. The
  checkpoint holds the last settlement date of each account (`"settled"`) and,
  between two pages, the account, date filter and page in progress. Each run
  reads the last week of an account again, for settlements Qonto shows late; the
  host absorbs the duplicates.
  """
  @behaviour Backfill.Connectors.Contract

  alias Backfill.Connectors.{Context, Descriptor, Error, Page, PreparedStream, Stream}
  alias BackfillQonto.Normalization

  @origin "https://thirdparty.qonto.com"
  @per_page 100
  # Qonto refuses page * per_page beyond 10,000 results for one filter.
  @last_page 100
  @overlap_seconds 7 * 24 * 3600

  @impl true
  def descriptor do
    %Descriptor{
      key: "qonto",
      provider: "qonto",
      name: "Qonto",
      package: "backfill_qonto",
      version: "0.1.0",
      host_requirement: "~> 0.1",
      auth: :api_token,
      auth_header: :raw,
      secret_names: ["api_token"],
      http_origins: [@origin],
      canonical_types: ["bank_account", "bank_transaction"],
      capabilities: [:poll, :discover_options],
      currency_capabilities: %{
        "currencies" => %{"mode" => "allowlist", "values" => ["EUR"]},
        "amountUnit" => "minor",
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
            "title" => "Qonto accounts",
            "description" => "Comma-separated account IDs. Leave blank to import all accounts.",
            "x-options" => true,
            "x-multi" => true
          },
          "import_start_date" => %{
            "type" => "string",
            "x-input" => "date",
            "title" => "Import start date"
          }
        }
      },
      streams: [
        %Stream{key: "bank_accounts", label: "Bank accounts", schedule: "0 3 * * *"},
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
    with {:ok, _start} <- start_date(settings), do: :ok
  end

  @impl true
  def test_connection(context) do
    with {:ok, accounts} <- bank_accounts(context) do
      {:ok,
       %{
         "provider" => "qonto",
         "connectionId" => context.connection_id,
         "bankAccountCount" => length(accounts)
       }}
    end
  end

  @impl true
  def discover_options(context, "account_ids", _query) do
    with {:ok, accounts} <- bank_accounts(context) do
      {:ok, Enum.map(accounts, &%{id: &1["id"], label: Normalization.account_name(&1)})}
    end
  end

  def discover_options(_context, _setting, _query),
    do: invalid(:unsupported, "Qonto only supports account discovery.")

  @impl true
  def prepare_stream(context, %Stream{key: key})
      when key in ~w(bank_accounts bank_transactions) do
    with {:ok, start} <- start_date(context.settings),
         {:ok, accounts} <- bank_accounts(context),
         {:ok, selected} <- select(accounts, context.settings["account_ids"]) do
      {:ok,
       %PreparedStream{
         # Accounts stay out of the partition: each one has its own checkpoint date,
         # so adding one does not import the others again.
         partition: if(key == "bank_transactions", do: %{"settledStart" => start}),
         context: %{
           "accounts" => selected,
           "selected_ids" => Enum.map(selected, & &1["id"]),
           "settled_start" => start && start <> "T00:00:00Z",
           "balance_as_of" => DateTime.utc_now() |> DateTime.to_iso8601()
         }
       }}
    end
  end

  def prepare_stream(_context, _stream),
    do: invalid(:unsupported, "Unknown Qonto import stream.")

  @impl true
  def fetch_page(_context, %Stream{key: "bank_accounts"}, prepared, _checkpoint) do
    accounts = prepared.context["accounts"]

    {:ok,
     %Page{
       records: wrap(accounts, "account"),
       next_checkpoint: %{"accountIds" => prepared.context["selected_ids"]},
       done?: true
     }}
  end

  def fetch_page(context, %Stream{key: "bank_transactions"}, prepared, checkpoint) do
    with {:ok, position} <- position(checkpoint, prepared.context),
         {:ok, body} <- get(context, "/v2/transactions", params(position)),
         {:ok, transactions} <- records(body["transactions"]),
         {:ok, more?} <- more?(body, position.page),
         {:ok, next} <- advance(position, transactions, more?, prepared.context) do
      account = Enum.find(prepared.context["accounts"], &(&1["id"] == position.account))

      {:ok,
       %Page{
         records: wrap([account], "account") ++ wrap(transactions, "transaction"),
         next_checkpoint: next,
         done?: not Map.has_key?(next, "account")
       }}
    end
  end

  def fetch_page(_context, _stream, _prepared, _checkpoint),
    do: invalid(:unsupported, "Unknown Qonto import stream.")

  @doc "Attachments of one transaction (`id` imported as `source_id`), see `BackfillQonto.Attachments`."
  def attachments(context, transaction_id),
    do: BackfillQonto.Attachments.list(context, transaction_id)

  @impl true
  def normalize(record, settings, context), do: Normalization.normalize(record, settings, context)

  # Where this page reads: the account in progress, or the first one of a new run.
  defp position(nil, context), do: position(%{"settled" => %{}}, context)

  defp position(
         %{"settled" => settled, "account" => account, "from" => from, "page" => page},
         context
       )
       when is_map(settled) and is_binary(account) and (is_binary(from) or is_nil(from)) and
              page in 1..@last_page do
    if account in context["selected_ids"] do
      {:ok, %{settled: settled, account: account, from: from, page: page}}
    else
      start_account(
        next_account(account, context) || hd(context["selected_ids"]),
        settled,
        context
      )
    end
  end

  defp position(%{"settled" => settled} = checkpoint, context)
       when is_map(settled) and map_size(checkpoint) == 1,
       do: start_account(hd(context["selected_ids"]), settled, context)

  defp position(_checkpoint, _context),
    do: invalid(:invalid_config, "Unsupported Qonto checkpoint format.")

  defp start_account(account, settled, context) do
    with {:ok, from} <- resume_date(settled[account], @overlap_seconds, context["settled_start"]),
         do: {:ok, %{settled: settled, account: account, from: from, page: 1}}
  end

  defp resume_date(nil, _overlap, start), do: {:ok, start}

  defp resume_date(settled_at, overlap, _start) do
    case DateTime.from_iso8601(settled_at) do
      {:ok, datetime, _offset} ->
        {:ok, datetime |> DateTime.add(-overlap) |> DateTime.to_iso8601()}

      _invalid ->
        invalid(:invalid_config, "Unsupported Qonto checkpoint format.")
    end
  end

  defp advance(position, transactions, more?, context) do
    last = last_settled(transactions) || position.settled[position.account]

    settled =
      if last, do: Map.put(position.settled, position.account, last), else: position.settled

    cond do
      more? and position.page < @last_page ->
        {:ok, checkpoint(settled, position.account, position.from, position.page + 1)}

      more? ->
        restart(position, settled, last)

      next = next_account(position.account, context) ->
        with {:ok, start} <- start_account(next, settled, context),
             do: {:ok, checkpoint(settled, next, start.from, 1)}

      true ->
        {:ok, %{"settled" => settled}}
    end
  end

  # One second back: Qonto does not say whether the date filter is inclusive.
  defp restart(position, settled, last) do
    with {:ok, from} <- resume_date(last, 1, nil) do
      if from in [nil, position.from],
        do: invalid(:invalid_payload, "Qonto pagination did not advance."),
        else: {:ok, checkpoint(settled, position.account, from, 1)}
    end
  end

  defp checkpoint(settled, account, from, page),
    do: %{"settled" => settled, "account" => account, "from" => from, "page" => page}

  defp last_settled(transactions) do
    transactions |> Enum.map(& &1["settled_at"]) |> Enum.filter(&is_binary/1) |> List.last()
  end

  defp next_account(account, context), do: Enum.find(context["selected_ids"], &(&1 > account))

  defp params(position) do
    %{
      "bank_account_id" => position.account,
      "status[]" => ["completed"],
      "settled_at_from" => position.from,
      "sort_by" => "settled_at:asc",
      "page" => position.page,
      "per_page" => @per_page
    }
  end

  defp more?(%{"meta" => %{"next_page" => nil}}, _page), do: {:ok, false}

  defp more?(%{"meta" => %{"next_page" => next}}, page) when is_integer(next) and next > page,
    do: {:ok, true}

  defp more?(_body, _page), do: invalid(:invalid_payload, "Qonto pagination did not advance.")

  defp bank_accounts(context) do
    with {:ok, body} <- get(context, "/v2/organization", %{}) do
      case body do
        %{"organization" => %{"bank_accounts" => accounts}} -> records(accounts)
        _invalid -> invalid(:invalid_payload, "Qonto response is missing its bank accounts.")
      end
    end
  end

  # Sorted by ID: the order in which a run walks the accounts.
  defp select(accounts, setting) do
    requested = String.split(setting || "", [",", " ", "\n", "\t"], trim: true)

    case Enum.filter(accounts, &(requested == [] or &1["id"] in requested)) do
      [] -> invalid(:invalid_config, "No selected Qonto account is available.")
      selected -> {:ok, Enum.sort_by(selected, & &1["id"])}
    end
  end

  defp start_date(settings) do
    case settings["import_start_date"] do
      empty when empty in [nil, ""] ->
        {:ok, nil}

      value when is_binary(value) ->
        case Date.from_iso8601(value) do
          {:ok, _date} -> {:ok, value}
          _invalid -> invalid(:invalid_config, "Qonto import start date must be an ISO date.")
        end

      _invalid ->
        invalid(:invalid_config, "Qonto import start date must be an ISO date.")
    end
  end

  defp get(context, path, params) do
    params = Map.reject(params, fn {_key, value} -> is_nil(value) end)

    case Context.request(context, %{url: @origin <> path, params: params}) do
      {:ok, %{status: status, body: body}} when status in 200..299 and is_map(body) -> {:ok, body}
      {:error, %Error{} = error} -> {:error, error}
      _response -> invalid(:invalid_payload, "Qonto returned an invalid response.")
    end
  end

  defp records(records) when is_list(records) do
    if Enum.all?(records, &(is_map(&1) and is_binary(&1["id"]) and &1["id"] != "")),
      do: {:ok, records},
      else: invalid(:invalid_payload, "Qonto returned a record without source identity.")
  end

  defp records(_invalid),
    do: invalid(:invalid_payload, "Qonto response is missing its record list.")

  defp wrap(records, type),
    do: Enum.map(records, &%{"qonto_record_type" => type, "record" => &1})

  defp invalid(kind, message), do: {:error, %Error{kind: kind, message: message}}
end
