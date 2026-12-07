# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillMercury.ConnectorTest do
  use ExUnit.Case, async: true

  alias Backfill.Connectors.{Context, Error, Item, Stream}
  alias BackfillMercury.Connector

  @stream %Stream{key: "bank_transactions", label: "Bank transactions"}
  @account %{
    "id" => "credit_123",
    "nickname" => "Founder card",
    "currentBalance" => "-125.5",
    "availableBalance" => 5000,
    "currency" => "usd",
    "status" => "active",
    "cards" => [%{"id" => "card_123"}],
    "currentPeriod" => %{"id" => "period_123"}
  }
  @transaction %{
    "id" => "transaction_123",
    "accountId" => "credit_123",
    "amount" => "-42.12",
    "currency" => "USD",
    "postedAt" => "2026-06-02T12:00:00Z",
    "createdAt" => "2026-06-02T11:00:00Z",
    "bankDescription" => "MERCURY COFFEE",
    "kind" => "creditCardTransaction",
    "status" => "posted",
    "details" => %{"creditCardInfo" => %{"id" => "card_123", "paymentMethod" => "virtual"}}
  }

  test "descriptor keeps stable Mercury source identities and separates credentials from settings" do
    descriptor = Connector.descriptor()
    assert descriptor.key == "mercury"
    assert descriptor.provider == "mercury"
    assert descriptor.package == "backfill_mercury"
    assert descriptor.auth == :api_token
    assert descriptor.secret_names == ["api_token"]
    refute Map.has_key?(descriptor.settings_schema["properties"], "api_token")
    assert Enum.map(descriptor.streams, & &1.key) == ["credit_accounts", "bank_transactions"]
  end

  test "connection checks account access without importing checking accounts" do
    context =
      context(%{}, fn request ->
        send(self(), {:request, request})

        case URI.parse(request.url).path do
          "/api/v1/accounts" -> response(%{"accounts" => [%{"id" => "checking_123"}]})
          "/api/v1/credit" -> response(%{"accounts" => [@account]})
        end
      end)

    assert {:ok, %{"accountCount" => 1, "creditAccountCount" => 1}} =
             Connector.test_connection(context)

    assert_received {:request, %{params: %{"limit" => 1}}}
    assert_received {:request, %{url: "https://api.mercury.com/api/v1/credit"}}

    assert {:ok, [%{id: "credit_123", label: "Founder card"}]} =
             Connector.discover_options(context, "account_ids", %{})
  end

  test "classified host errors retain retry and auth semantics without exposing provider bodies" do
    for error <- [
          %Error{kind: :auth, message: "Authentication rejected"},
          %Error{kind: :throttled, message: "Retry later", retry_after_ms: 2000},
          %Error{kind: :transient, message: "Unavailable"}
        ] do
      context = context(%{}, fn _request -> {:error, error} end)
      assert {:error, ^error} = Connector.test_connection(context)
      assert {:error, ^error} = Connector.prepare_stream(context, @stream)
    end
  end

  test "partitions retain sorted account and card filters plus import start date" do
    settings = %{
      "account_ids" => "credit_z, credit_123",
      "card_ids" => "card_z card_123",
      "import_start_date" => "2026-06-01"
    }

    context = context(settings)
    assert {:ok, prepared} = Connector.prepare_stream(context, @stream)

    assert prepared.partition == %{
             "accountIds" => ["credit_123", "credit_z"],
             "cardIds" => ["card_123", "card_z"],
             "postedStart" => "2026-06-01"
           }

    assert {:error, %Error{kind: :invalid_config}} =
             Connector.validate_settings(%{"import_start_date" => "2026-02-30"})

    assert :ok = Connector.validate_settings(%{"import_start_date" => ""})
  end

  test "account records precede transactions and reference source identities instead of database IDs" do
    context = context()
    assert {:ok, prepared} = Connector.prepare_stream(context, @stream)
    assert {:ok, page} = Connector.fetch_page(context, @stream, prepared, nil)
    assert [account, transaction] = normalize_page(page, prepared)
    assert %Item{document_type: "bank_account", source_id: "credit_123"} = account
    assert account.payload["current_balance"] == "-125.50"
    assert account.payload["available_balance"] == "5000.00"
    assert account.payload["currency"] == "USD"
    assert account.payload["account_type"] == "credit_card"
    assert %Item{document_type: "bank_transaction", source_id: "transaction_123"} = transaction
    assert transaction.references == %{"bank_account_id" => {"bank_account", "credit_123"}}
    assert transaction.payload["amount"] == "-42.12"
    assert transaction.payload["transaction_type"] == "credit_card_charge"
    refute Map.has_key?(transaction.payload, "status")
    assert transaction.payload["metadata"]["mercury"]["cardPaymentMethod"] == "virtual"
    assert page.next_checkpoint == %{"cursorValue" => "transaction_123"}
    assert page.done?
  end

  test "provider cursor stays opaque and resumes with ascending order and configured filters" do
    settings = %{"card_ids" => "card_123", "import_start_date" => "2026-06-01"}

    context =
      context(settings, fn request ->
        send(self(), {:request, request})

        if String.ends_with?(request.url, "/credit") do
          response(%{"accounts" => [@account]})
        else
          response(%{
            "transactions" => [@transaction],
            "page" => %{"nextPage" => "opaque/+?token=2"}
          })
        end
      end)

    assert {:ok, prepared} = Connector.prepare_stream(context, @stream)

    assert {:ok, page} =
             Connector.fetch_page(context, @stream, prepared, %{"cursorValue" => "opaque?first"})

    refute page.done?
    assert page.next_checkpoint == %{"cursorValue" => "opaque/+?token=2"}

    assert_received {:request,
                     %{
                       params: %{
                         "start_after" => "opaque?first",
                         "order" => "asc",
                         "limit" => 999,
                         "postedStart" => "2026-06-01",
                         "cardId" => ["card_123"]
                       }
                     }}
  end

  test "empty terminal pages preserve the entire previous checkpoint" do
    context = transaction_context(%{"transactions" => []})
    assert {:ok, prepared} = Connector.prepare_stream(context, @stream)
    previous = %{"cursorValue" => "old-cursor", "provider_marker" => "preserve"}
    assert {:ok, page} = Connector.fetch_page(context, @stream, prepared, previous)
    assert page.next_checkpoint == previous
    assert page.done?
    assert [%Item{document_type: "bank_account"}] = normalize_page(page, prepared)
  end

  test "empty pages with explicit next tokens advance, but stalled pagination fails" do
    context = transaction_context(%{"transactions" => [], "page" => %{"nextPage" => "next"}})
    assert {:ok, prepared} = Connector.prepare_stream(context, @stream)

    assert {:ok, page} =
             Connector.fetch_page(context, @stream, prepared, %{"cursorValue" => "before"})

    refute page.done?
    assert page.next_checkpoint == %{"cursorValue" => "next"}

    for body <- [
          %{"transactions" => [], "hasMore" => true},
          %{"transactions" => [], "page" => %{"nextPage" => "before"}}
        ] do
      context = transaction_context(body)

      assert {:error, %Error{kind: :invalid_payload}} =
               Connector.fetch_page(context, @stream, prepared, %{"cursorValue" => "before"})
    end
  end

  test "full transaction pages use the last source ID without exceeding host record budget" do
    records = Enum.map(1..999, &Map.put(@transaction, "id", "transaction_#{&1}"))
    context = transaction_context(%{"transactions" => records})
    assert {:ok, prepared} = Connector.prepare_stream(context, @stream)
    assert {:ok, page} = Connector.fetch_page(context, @stream, prepared, nil)
    assert length(page.records) == 1000
    refute page.done?
    assert page.next_checkpoint == %{"cursorValue" => "transaction_999"}
  end

  test "malformed provider lists and unsupported checkpoints fail without advancing" do
    for body <- [
          %{},
          %{"transactions" => "not-a-list"},
          %{"transactions" => [%{"amount" => "1.00"}]}
        ] do
      context = transaction_context(body)
      assert {:ok, prepared} = Connector.prepare_stream(context, @stream)

      assert {:error, %Error{kind: :invalid_payload}} =
               Connector.fetch_page(context, @stream, prepared, nil)
    end

    context = context()
    assert {:ok, prepared} = Connector.prepare_stream(context, @stream)

    assert {:error, %Error{kind: :invalid_config}} =
             Connector.fetch_page(context, @stream, prepared, %{"unknown" => 1})
  end

  test "normalization preserves large amounts and sub-cent precision without floats or rounding" do
    context = context()
    assert {:ok, prepared} = Connector.prepare_stream(context, @stream)

    for {amount, expected} <- [
          {"9007199254740993.01", "9007199254740993.01"},
          {"-0.001", "-0.001"},
          {"1.23e2", "123.00"},
          {125, "125.00"}
        ] do
      assert {:ok, [item]} =
               normalize_transaction(Map.put(@transaction, "amount", amount), prepared)

      assert item.payload["amount"] == expected
    end

    for amount <- [1.23, "NaN", "Infinity", "1e1000000", nil, ""] do
      assert {:error, %Error{kind: :invalid_payload}} =
               normalize_transaction(Map.put(@transaction, "amount", amount), prepared)
    end
  end

  test "posted or created dates and named skip reasons match credit-card import scope" do
    assert {:ok, prepared} = Connector.prepare_stream(context(), @stream)

    for status <- ~w(cancelled failed blocked) do
      expected = "mercury_status_#{status}"

      assert {:skip, ^expected,
              %{"sourceId" => "transaction_123", "documentType" => "bank_transaction"}} =
               normalize_transaction(Map.put(@transaction, "status", status), prepared)
    end

    assert {:skip, "missing_posted_or_created_date", %{"sourceId" => "transaction_123"}} =
             normalize_transaction(Map.drop(@transaction, ~w(postedAt createdAt)), prepared)

    assert {:ok, [item]} = normalize_transaction(Map.delete(@transaction, "postedAt"), prepared)
    assert item.payload["posted_at"] == @transaction["createdAt"]

    checking = %{
      "id" => "checking_tx",
      "accountId" => "checking",
      "postedAt" => "2026-06-02T12:00:00Z",
      "kind" => "ach",
      "amount" => "20.00"
    }

    assert {:skip, "not_mercury_credit_transaction", %{"sourceId" => "checking_tx"}} =
             normalize_transaction(checking, prepared)
  end

  test "credit account, statement period, and card aliases map to the same stable source" do
    second = %{"id" => "credit_second", "currentBalance" => 0, "availableBalance" => 0}
    context = context(%{}, fn _request -> response(%{"accounts" => [@account, second]}) end)
    assert {:ok, prepared} = Connector.prepare_stream(context, @stream)

    for reference <- [
          %{"accountId" => "credit_123"},
          %{"creditAccount" => %{"id" => "credit_123"}},
          %{"creditAccountPeriodId" => "period_123"},
          %{"details" => %{"creditCardInfo" => %{"id" => "card_123"}}}
        ] do
      transaction = @transaction |> Map.drop(~w(accountId details)) |> Map.merge(reference)
      assert {:ok, [item]} = normalize_transaction(transaction, prepared)
      assert item.references["bank_account_id"] == {"bank_account", "credit_123"}
    end

    assert {:skip, "missing_backfill_credit_account", %{"sourceId" => "transaction_123"}} =
             normalize_transaction(Map.drop(@transaction, ~w(accountId details)), prepared)
  end

  test "a known unselected account never falls back into the single selected account" do
    second =
      Map.put(@account, "id", "credit_second")
      |> Map.put("cards", [])
      |> Map.delete("currentPeriod")

    context =
      context(%{"account_ids" => "credit_123"}, fn _request ->
        response(%{"accounts" => [@account, second]})
      end)

    assert {:ok, prepared} = Connector.prepare_stream(context, @stream)
    transaction = @transaction |> Map.put("accountId", "credit_second") |> Map.delete("details")

    assert {:skip, "missing_backfill_credit_account", %{"sourceId" => "transaction_123"}} =
             normalize_transaction(transaction, prepared)
  end

  test "card filters also guard unexpected provider results" do
    context = context(%{"card_ids" => "other_card"})
    assert {:ok, prepared} = Connector.prepare_stream(context, @stream)

    assert {:skip, "unselected_mercury_card", %{"sourceId" => "transaction_123"}} =
             normalize_transaction(@transaction, prepared)
  end

  test "transaction types, currency, and source bookkeeping metadata survive normalization" do
    assert {:ok, prepared} = Connector.prepare_stream(context(), @stream)

    for {kind, amount, expected} <- [
          {"creditCardCredit", "10.00", "credit_card_credit"},
          {"wireFee", "-10.00", "bank_fee"},
          {"cardInternationalTransactionFeeRebateReversal", "-10.00", "credit_card_credit"},
          {"creditAccountPayment", "10.00", "credit_card_payment"},
          {"unknown", "0.00", "expense"}
        ] do
      transaction =
        Map.merge(@transaction, %{
          "kind" => kind,
          "amount" => amount,
          "currency" => "kwd",
          "relatedTransactions" => [%{"id" => "related"}],
          "attachments" => [%{"id" => "attachment"}]
        })

      assert {:ok, [item]} = normalize_transaction(transaction, prepared)
      assert item.payload["transaction_type"] == expected
      assert item.payload["currency"] == "KWD"
      assert item.payload["metadata"]["mercury"]["relatedTransactionIds"] == ["related"]
      assert item.payload["metadata"]["mercury"]["attachmentCount"] == 1
    end
  end

  test "standalone account refresh uses the original unpartitioned stream" do
    stream = %Stream{key: "credit_accounts", label: "Credit accounts"}
    context = context()
    assert {:ok, prepared} = Connector.prepare_stream(context, stream)
    assert is_nil(prepared.partition)
    assert {:ok, page} = Connector.fetch_page(context, stream, prepared, nil)
    assert page.done?
    assert [%Item{source_id: "credit_123"}] = normalize_page(page, prepared)
  end

  defp normalize_transaction(transaction, prepared),
    do:
      Connector.normalize(
        %{"mercury_record_type" => "transaction", "record" => transaction},
        %{},
        prepared.context
      )

  defp normalize_page(page, prepared) do
    Enum.flat_map(page.records, fn record ->
      assert {:ok, items} =
               Connector.normalize(record, %{}, Map.merge(prepared.context, page.context))

      items
    end)
  end

  defp transaction_context(body) do
    context(%{}, fn request ->
      if String.ends_with?(request.url, "/credit"),
        do: response(%{"accounts" => [@account]}),
        else: response(body)
    end)
  end

  defp context(settings \\ %{}, http \\ nil) do
    http =
      http ||
        fn request ->
          if String.ends_with?(request.url, "/credit"),
            do: response(%{"accounts" => [@account]}),
            else: response(%{"transactions" => [@transaction]})
        end

    %Context{
      tenant_id: "tenant",
      connection_id: "connection",
      run_id: "run",
      settings: settings,
      deadline: System.monotonic_time(:millisecond) + 30_000,
      http: http
    }
  end

  defp response(body), do: {:ok, %{status: 200, headers: %{}, body: body}}
end
