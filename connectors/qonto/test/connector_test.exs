# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillQonto.ConnectorTest do
  use ExUnit.Case, async: true

  alias Backfill.Connectors.{Context, Error, Item, Stream}
  alias BackfillQonto.Connector

  @transactions %Stream{key: "bank_transactions", label: "Bank transactions"}
  @accounts %Stream{key: "bank_accounts", label: "Bank accounts"}

  @main %{
    "id" => "acc-a",
    "name" => "Compte principal",
    "iban" => "FR7616958000010000000001234",
    "currency" => "EUR",
    "balance" => "1234.56",
    "balance_cents" => 123_456,
    "authorized_balance_cents" => 120_000,
    "status" => "active",
    "main" => true
  }
  @savings %{@main | "id" => "acc-b", "name" => "Réserve", "status" => "closed", "main" => false}

  @card %{
    "id" => "tx-1",
    "transaction_id" => "ma-societe-1-transaction-1",
    "bank_account_id" => "acc-a",
    "amount_cents" => 4212,
    "currency" => "EUR",
    "side" => "debit",
    "operation_type" => "card",
    "status" => "completed",
    "settled_at" => "2026-06-02T12:00:00.500Z",
    "emitted_at" => "2026-06-01T09:00:00.000Z",
    "label" => "OVH SAS",
    "clean_counterparty_name" => "OVH",
    "vat_amount_cents" => 702,
    "vat_rate" => 20,
    "note" => "Serveur",
    "reference" => nil,
    "attachment_ids" => ["att-1"],
    "card_last_digits" => "4242",
    "cashflow_category" => %{"id" => "c1", "name" => "IT"}
  }

  describe "descriptor" do
    test "sends the API key alone and keeps it out of the settings" do
      descriptor = Connector.descriptor()

      assert {descriptor.key, descriptor.provider, descriptor.package} ==
               {"qonto", "qonto", "backfill_qonto"}

      assert {descriptor.auth, descriptor.auth_header} == {:api_token, :raw}
      assert descriptor.secret_names == ["api_token"]
      assert descriptor.http_origins == ["https://thirdparty.qonto.com"]
      refute Map.has_key?(descriptor.settings_schema["properties"], "api_token")

      assert [%{key: "bank_accounts"}, %{key: "bank_transactions", default_enabled?: true}] =
               descriptor.streams
    end

    test "validates the import start date" do
      assert :ok = Connector.validate_settings(%{})
      assert :ok = Connector.validate_settings(%{"import_start_date" => ""})
      assert :ok = Connector.validate_settings(%{"import_start_date" => "2026-06-01"})

      for value <- ["2026-02-30", 12] do
        assert {:error, %Error{kind: :invalid_config}} =
                 Connector.validate_settings(%{"import_start_date" => value})
      end
    end
  end

  describe "connection" do
    test "lists the organization's accounts for the test and the account choice" do
      context = context(%{})
      assert {:ok, %{"bankAccountCount" => 2}} = Connector.test_connection(context)

      assert {:ok, [%{id: "acc-a", label: "Compte principal"}, %{id: "acc-b"}]} =
               Connector.discover_options(context, "account_ids", %{})

      assert {:error, %Error{kind: :unsupported}} =
               Connector.discover_options(context, "card_ids", %{})
    end

    test "host errors keep their retry semantics" do
      error = %Error{kind: :throttled, message: "Retry later", retry_after_ms: 2000}
      context = context(%{}, fn _ -> {:error, error} end)
      assert {:error, ^error} = Connector.test_connection(context)
      assert {:error, ^error} = Connector.prepare_stream(context, @transactions)
    end

    test "malformed organizations fail" do
      for body <- [%{}, %{"organization" => %{"bank_accounts" => [%{"name" => "sans id"}]}}] do
        context = context(%{}, fn _ -> response(body) end)

        assert {:error, %Error{kind: :invalid_payload}} =
                 Connector.prepare_stream(context, @transactions)
      end
    end

    test "a selection without any known account fails instead of importing nothing" do
      context = context(%{"account_ids" => "acc-unknown"})

      assert {:error, %Error{kind: :invalid_config}} =
               Connector.prepare_stream(context, @transactions)
    end
  end

  describe "bank accounts" do
    test "are imported in one page with exact balances" do
      context = context(%{})
      {:ok, prepared} = Connector.prepare_stream(context, @accounts)
      assert prepared.partition == nil
      assert {:ok, page} = Connector.fetch_page(context, @accounts, prepared, nil)
      assert page.done?
      assert [main, savings] = normalize(page, prepared)

      assert %Item{document_type: "bank_account", source_id: "acc-a", payload: payload} = main

      assert %{
               "institution_name" => "Qonto",
               "name" => "Compte principal",
               "account_type" => "checking",
               "mask" => "1234",
               "currency" => "EUR",
               "current_balance" => "1234.56",
               "available_balance" => "1200.00",
               "status" => "active"
             } = payload

      assert savings.payload["status"] == "closed"
      refute inspect(payload) =~ @main["iban"]
    end
  end

  describe "transaction pages" do
    test "filter settled transactions of one account, in ascending order" do
      context = context(%{"import_start_date" => "2026-06-01", "account_ids" => "acc-a"})
      {:ok, prepared} = Connector.prepare_stream(context, @transactions)
      assert prepared.partition == %{"settledStart" => "2026-06-01"}
      assert {:ok, page} = Connector.fetch_page(context, @transactions, prepared, nil)

      assert_received {:request, "/v2/transactions", params}

      assert params == %{
               "bank_account_id" => "acc-a",
               "status[]" => ["completed"],
               "settled_at_from" => "2026-06-01T00:00:00Z",
               "sort_by" => "settled_at:asc",
               "page" => 1,
               "per_page" => 100
             }

      assert page.done?

      assert [%Item{document_type: "bank_account"}, %Item{source_id: "tx-1"}] =
               normalize(page, prepared)

      assert page.next_checkpoint == %{"settled" => %{"acc-a" => "2026-06-02T12:00:00.500Z"}}
    end

    test "walk every page of every account, then resume each account from its own date" do
      later = %{@card | "id" => "tx-2", "settled_at" => "2026-06-03T08:00:00.000Z"}

      context =
        context(%{}, fn
          %{params: %{"bank_account_id" => "acc-a", "page" => 1}} -> page([@card], 2)
          %{params: %{"bank_account_id" => "acc-a", "page" => 2}} -> page([later], nil)
          %{params: %{"bank_account_id" => "acc-b"}} -> page([], nil)
          _organization -> organization()
        end)

      {:ok, prepared} = Connector.prepare_stream(context, @transactions)

      assert {:ok, first} = Connector.fetch_page(context, @transactions, prepared, nil)
      refute first.done?

      assert {:ok, second} =
               Connector.fetch_page(context, @transactions, prepared, first.next_checkpoint)

      refute second.done?

      assert {:ok, third} =
               Connector.fetch_page(context, @transactions, prepared, second.next_checkpoint)

      assert third.done?
      assert third.next_checkpoint == %{"settled" => %{"acc-a" => later["settled_at"]}}

      flush()

      assert {:ok, _page} =
               Connector.fetch_page(context, @transactions, prepared, third.next_checkpoint)

      # A week before the last import, for settlements Qonto shows late.
      assert_received {:request, _path, %{"settled_at_from" => "2026-05-27T08:00:00.000Z"}}
    end

    test "a resumed page keeps the date filter its numbering depends on" do
      context = context(%{}, fn %{params: %{"page" => n}} -> page([@card], n + 1) end)
      prepared = prepared()
      checkpoint = %{"settled" => %{"acc-a" => "2026-05-01T10:00:00.000Z"}}

      {:ok, first} = Connector.fetch_page(context, @transactions, prepared, checkpoint)
      {:ok, _next} = Connector.fetch_page(context, @transactions, prepared, first.next_checkpoint)

      assert_received {:request, _, %{"page" => 1, "settled_at_from" => from}}
      assert_received {:request, _, %{"page" => 2, "settled_at_from" => ^from}}
    end

    test "start again from the last date before Qonto's 10,000 results limit" do
      context = context(%{}, fn _ -> page([@card], 101) end)

      checkpoint = %{
        "settled" => %{},
        "account" => "acc-a",
        "from" => "2026-01-01T00:00:00Z",
        "page" => 100
      }

      {:ok, page} = Connector.fetch_page(context, @transactions, prepared(), checkpoint)
      refute page.done?

      assert %{"account" => "acc-a", "from" => "2026-06-02T11:59:59.500Z", "page" => 1} =
               page.next_checkpoint

      stuck = %{checkpoint | "from" => "2026-06-02T11:59:59.500Z"}

      assert {:error, %Error{kind: :invalid_payload}} =
               Connector.fetch_page(context, @transactions, prepared(), stuck)
    end

    test "a progress on an account no longer selected moves on to the next one" do
      context = context(%{}, fn _ -> page([], nil) end)

      checkpoint = %{
        "settled" => %{"acc-0" => "2026-05-01T10:00:00.000Z"},
        "account" => "acc-0",
        "from" => nil,
        "page" => 3
      }

      {:ok, _page} = Connector.fetch_page(context, @transactions, prepared(), checkpoint)
      assert_received {:request, _, %{"bank_account_id" => "acc-a", "page" => 1} = params}
      refute Map.has_key?(params, "settled_at_from")
    end

    test "pagination that does not advance and malformed lists fail" do
      for body <- [
            %{"transactions" => [@card], "meta" => %{"next_page" => 1}},
            %{"transactions" => [@card], "meta" => %{"next_page" => "2"}},
            %{"transactions" => [@card]},
            %{"transactions" => [%{"side" => "debit"}], "meta" => %{"next_page" => nil}},
            %{"meta" => %{"next_page" => nil}}
          ] do
        context = context(%{}, fn _ -> response(body) end)

        assert {:error, %Error{kind: :invalid_payload}} =
                 Connector.fetch_page(context, @transactions, prepared(), nil)
      end
    end

    test "an unknown checkpoint fails" do
      for checkpoint <- [%{"cursorValue" => "x"}, %{"settled" => %{}, "account" => "acc-a"}] do
        assert {:error, %Error{kind: :invalid_config}} =
                 Connector.fetch_page(context(%{}), @transactions, prepared(), checkpoint)
      end
    end
  end

  describe "transactions" do
    test "keep the bank's details and reference their account" do
      assert {:ok, [item]} = normalize_transaction(@card)
      assert item.references == %{"bank_account_id" => {"bank_account", "acc-a"}}

      assert %{
               "amount" => "-42.12",
               "currency" => "EUR",
               "posted_at" => "2026-06-02T12:00:00.500Z",
               "authorized_at" => "2026-06-01T09:00:00.000Z",
               "description" => "OVH SAS",
               "merchant_name" => "OVH",
               "category" => "IT",
               "transaction_type" => "expense",
               "metadata" => %{"qonto" => metadata}
             } = item.payload

      assert %{
               "transactionId" => "ma-societe-1-transaction-1",
               "operationType" => "card",
               "vatAmountCents" => 702,
               "vatRate" => 20,
               "note" => "Serveur",
               "attachmentCount" => 1,
               "cardLastDigits" => "4242"
             } = metadata
    end

    test "are signed and typed by side and operation" do
      for {side, operation, amount, type} <- [
            {"debit", "card", "-42.12", "expense"},
            {"debit", "transfer", "-42.12", "expense"},
            {"debit", "qonto_fee", "-42.12", "bank_fee"},
            {"credit", "qonto_fee", "42.12", "refund"},
            {"credit", "card", "42.12", "refund"},
            {"credit", "income", "42.12", "deposit"}
          ] do
        assert {:ok, [item]} =
                 normalize_transaction(%{@card | "side" => side, "operation_type" => operation})

        assert {item.payload["amount"], item.payload["transaction_type"]} == {amount, type}
      end
    end

    test "use exact cents, never a float" do
      for {cents, expected} <- [{5, "-0.05"}, {900_719_925_474_099_301, "-9007199254740993.01"}] do
        assert {:ok, [item]} = normalize_transaction(%{@card | "amount_cents" => cents})
        assert item.payload["amount"] == expected
      end

      for cents <- [42.12, "4212", nil, -1] do
        assert {:error, %Error{kind: :invalid_payload}} =
                 normalize_transaction(%{@card | "amount_cents" => cents})
      end
    end

    test "are skipped with a reason when they cannot be imported" do
      for {changes, reason} <- [
            {%{"status" => "pending"}, "qonto_not_completed"},
            {%{"settled_at" => nil}, "missing_settled_at"},
            {%{"side" => "other"}, "qonto_unknown_side"},
            {%{"currency" => "USD"}, "qonto_unsupported_currency"},
            {%{"bank_account_id" => "acc-z"}, "unselected_qonto_account"}
          ] do
        assert {:skip, ^reason, %{"sourceId" => "tx-1", "documentType" => "bank_transaction"}} =
                 normalize_transaction(Map.merge(@card, changes))
      end
    end
  end

  defp prepared do
    {:ok, prepared} = Connector.prepare_stream(context(%{}), @transactions)
    flush()
    prepared
  end

  defp normalize_transaction(transaction) do
    Connector.normalize(
      %{"qonto_record_type" => "transaction", "record" => transaction},
      %{},
      prepared().context
    )
  end

  defp normalize(page, prepared) do
    Enum.flat_map(page.records, fn record ->
      {:ok, items} = Connector.normalize(record, %{}, prepared.context)
      items
    end)
  end

  defp context(settings, responder \\ &default_response/1) do
    test = self()

    %Context{
      tenant_id: "tenant",
      connection_id: "primary",
      run_id: "run",
      settings: settings,
      deadline: System.monotonic_time(:millisecond) + 60_000,
      http: fn request ->
        send(test, {:request, URI.parse(request.url).path, request.params})
        responder.(request)
      end
    }
  end

  defp default_response(%{url: "https://thirdparty.qonto.com/v2/organization"}),
    do: organization()

  defp default_response(%{url: "https://thirdparty.qonto.com/v2/transactions"}),
    do: page([@card], nil)

  defp organization,
    do: response(%{"organization" => %{"bank_accounts" => [@main, @savings]}})

  defp page(transactions, next),
    do: response(%{"transactions" => transactions, "meta" => %{"next_page" => next}})

  defp response(body), do: {:ok, %{status: 200, headers: %{}, body: body}}

  defp flush do
    receive do
      {:request, _, _} -> flush()
    after
      0 -> :ok
    end
  end
end
