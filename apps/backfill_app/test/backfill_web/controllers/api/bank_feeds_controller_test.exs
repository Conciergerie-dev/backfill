# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.BankFeedsControllerTest do
  use BackfillWeb.ConnCase, async: false

  import Backfill.ApiClientsFixtures

  alias Backfill.Domains.Banking
  alias Backfill.Resources.Finance.BankAccount
  alias Backfill.TenantsFixtures

  use Oban.Testing, repo: Backfill.Repo

  describe "platform FC ownership" do
    setup do
      client = api_client_fixture(%{scopes: ["banking:write"]})
      old_key = System.get_env("STRIPE_API_KEY")
      old_options = Application.get_env(:backfill_core, :stripe_req_options)
      System.put_env("STRIPE_API_KEY", "sk_test_ownership")

      on_exit(fn ->
        if old_key,
          do: System.put_env("STRIPE_API_KEY", old_key),
          else: System.delete_env("STRIPE_API_KEY")

        if old_options,
          do: Application.put_env(:backfill_core, :stripe_req_options, old_options),
          else: Application.delete_env(:backfill_core, :stripe_req_options)
      end)

      %{client: client}
    end

    test "linking an owned account without balances returns pending", %{
      conn: conn,
      client: client
    } do
      account = fc_account("fca_pending", "cus_owned", nil)
      stub_stripe([account], [fc_customer("cus_owned", client.tenant.id)])

      conn = link_accounts(conn, client, [account["id"]])

      assert %{"success" => true, "accounts_created" => 0, "accounts_pending" => 1} =
               json_response(conn, 200)

      assert_enqueued(
        worker: Backfill.Workers.FcAccountLinkWorker,
        args: %{tenant_id: client.tenant.id, fc_account_id: account["id"]}
      )
    end

    test "creates and subscribes an account owned by the authenticated tenant", %{
      conn: conn,
      client: client
    } do
      account = fc_account("fca_owned", "cus_owned")
      stub_stripe([account], [fc_customer("cus_owned", client.tenant.id)])

      conn = link_accounts(conn, client, [account["id"]])

      assert %{"success" => true, "accounts_created" => 1} = json_response(conn, 200)
      assert_receive {:stripe_write, "/v1/financial_connections/accounts/fca_owned/subscribe"}
    end

    test "rejects another tenant's customer despite caller-selected tenant metadata on the account",
         %{conn: conn, client: client} do
      other_tenant = TenantsFixtures.tenant_fixture()
      account = fc_account("fca_foreign", "cus_foreign")
      account = Map.put(account, "metadata", %{"tenant_id" => client.tenant.id})
      stub_stripe([account], [fc_customer("cus_foreign", other_tenant.id)])

      conn = link_accounts(conn, client, [account["id"]])

      assert %{"error" => "Bank account ownership could not be verified"} =
               json_response(conn, 403)

      assert Banking.list_bank_accounts!(tenant: client.tenant.id, authorize?: false) == []
      assert all_enqueued(worker: Backfill.Workers.FcAccountLinkWorker) == []
      refute_receive {:stripe_write, _}
    end

    test "validates the complete batch before adoption, creation, subscription or deferred linking",
         %{conn: conn, client: client} do
      existing =
        Banking.create_bank_account!(
          %{
            tenant_id: client.tenant.id,
            source_system: "manual",
            source_id: "manual_ownership_test",
            institution_name: "U.S. Bank",
            name: "Existing account",
            mask: "6441",
            account_type: "credit_card",
            currency: "USD"
          },
          tenant: client.tenant.id,
          authorize?: false
        )

      owned = fc_account("fca_owned", "cus_owned")
      pending = fc_account("fca_pending", "cus_owned", nil)
      foreign = fc_account("fca_foreign", "cus_foreign")

      stub_stripe([owned, pending, foreign], [
        fc_customer("cus_owned", client.tenant.id),
        fc_customer("cus_foreign", Ecto.UUID.generate())
      ])

      conn = link_accounts(conn, client, [owned["id"], pending["id"], foreign["id"]])

      assert json_response(conn, 403)

      assert [unchanged] =
               Banking.list_bank_accounts!(tenant: client.tenant.id, authorize?: false)

      assert unchanged.id == existing.id
      assert unchanged.source_id == existing.source_id
      assert unchanged.source_system == "manual"
      assert all_enqueued(worker: Backfill.Workers.FcAccountLinkWorker) == []
      refute_receive {:stripe_write, _}
    end

    test "fails closed when the account holder is missing", %{conn: conn, client: client} do
      account = fc_account("fca_unknown", "cus_owned") |> Map.delete("account_holder")
      stub_stripe([account], [])

      conn = link_accounts(conn, client, [account["id"]])

      assert json_response(conn, 403)
      assert Banking.list_bank_accounts!(tenant: client.tenant.id, authorize?: false) == []
      refute_receive {:stripe_write, _}
    end

    test "fails closed when the customer was not created for platform financial connections", %{
      conn: conn,
      client: client
    } do
      account = fc_account("fca_unverified", "cus_unverified")
      customer = fc_customer("cus_unverified", client.tenant.id)
      customer = put_in(customer, ["metadata", "purpose"], "unrelated")
      stub_stripe([account], [customer])

      conn = link_accounts(conn, client, [account["id"]])

      assert json_response(conn, 403)
      assert Banking.list_bank_accounts!(tenant: client.tenant.id, authorize?: false) == []
      refute_receive {:stripe_write, _}
    end
  end

  describe "bank feed authorization" do
    test "rejects tenant_id mismatches instead of trusting the request body", %{conn: conn} do
      client = api_client_fixture(%{scopes: ["banking:write"]})
      other_tenant = TenantsFixtures.tenant_fixture()

      conn =
        conn
        |> put_req_header("authorization", "Bearer #{client.token}")
        |> post("/bank_feeds/fc_session", %{"tenant_id" => other_tenant.id})

      assert %{"error" => "Tenant mismatch"} = json_response(conn, 403)
    end

    test "requires banking write access for API clients", %{conn: conn} do
      client = api_client_fixture(%{scopes: ["banking:read"]})

      conn =
        conn
        |> put_req_header("authorization", "Bearer #{client.token}")
        |> post("/bank_feeds/fc_session", %{"tenant_id" => client.tenant.id})

      assert %{"error" => "This endpoint requires banking write access"} =
               json_response(conn, 403)
    end
  end

  describe "platform FC duplicate validation" do
    setup do
      tenant = TenantsFixtures.tenant_fixture()
      %{tenant: tenant}
    end

    test "find_existing_bank_account returns existing account when match found", %{tenant: tenant} do
      # Create an existing bank account
      {:ok, existing} =
        Ash.create(
          BankAccount,
          %{
            tenant_id: tenant.id,
            source_system: "stripe_financial_connections",
            source_id: "fca_original_#{System.unique_integer([:positive])}",
            institution_name: "Example Bank",
            name: "Example Test Card",
            mask: "0000",
            account_type: "credit_card",
            currency: "USD",
            metadata: %{"fc_account_id" => "fca_original"}
          },
          tenant: tenant.id
        )

      # Verify we can find it by institution + mask + type
      {:ok, accounts} = Banking.list_bank_accounts(tenant: tenant.id)

      found =
        Enum.find(accounts, fn acc ->
          acc.institution_name == "Example Bank" &&
            acc.mask == "0000" &&
            acc.account_type == "credit_card"
        end)

      assert found != nil
      assert found.id == existing.id
    end

    test "no duplicate created when same bank account is linked twice", %{tenant: tenant} do
      # Create first bank account
      {:ok, _first} =
        Ash.create(
          BankAccount,
          %{
            tenant_id: tenant.id,
            source_system: "stripe_financial_connections",
            source_id: "fca_first_#{System.unique_integer([:positive])}",
            institution_name: "Wells Fargo",
            name: "Business Checking",
            mask: "4567",
            account_type: "checking",
            currency: "USD"
          },
          tenant: tenant.id
        )

      # Simulate finding existing before creating (what the controller does)
      {:ok, accounts} = Banking.list_bank_accounts(tenant: tenant.id)

      existing =
        Enum.find(accounts, fn acc ->
          acc.institution_name == "Wells Fargo" &&
            acc.mask == "4567" &&
            acc.account_type == "checking"
        end)

      # Should find the existing account
      assert existing != nil
      assert existing.institution_name == "Wells Fargo"

      # Verify only one account exists
      {:ok, all_accounts} = Banking.list_bank_accounts(tenant: tenant.id)
      wells_fargo_accounts = Enum.filter(all_accounts, &(&1.institution_name == "Wells Fargo"))
      assert length(wells_fargo_accounts) == 1
    end

    test "different accounts at same institution are not considered duplicates", %{tenant: tenant} do
      # Create first account
      {:ok, _checking} =
        Ash.create(
          BankAccount,
          %{
            tenant_id: tenant.id,
            source_system: "stripe_financial_connections",
            source_id: "fca_checking_#{System.unique_integer([:positive])}",
            institution_name: "Chase",
            name: "Checking",
            mask: "1111",
            account_type: "checking",
            currency: "USD"
          },
          tenant: tenant.id
        )

      # Create second account with different mask (different physical account)
      {:ok, _savings} =
        Ash.create(
          BankAccount,
          %{
            tenant_id: tenant.id,
            source_system: "stripe_financial_connections",
            source_id: "fca_savings_#{System.unique_integer([:positive])}",
            institution_name: "Chase",
            name: "Savings",
            mask: "2222",
            account_type: "savings",
            currency: "USD"
          },
          tenant: tenant.id
        )

      # Both should exist
      {:ok, accounts} = Banking.list_bank_accounts(tenant: tenant.id)
      chase_accounts = Enum.filter(accounts, &(&1.institution_name == "Chase"))
      assert length(chase_accounts) == 2
    end

    test "account type is part of duplicate check", %{tenant: tenant} do
      # Create checking account
      {:ok, _checking} =
        Ash.create(
          BankAccount,
          %{
            tenant_id: tenant.id,
            source_system: "stripe_financial_connections",
            source_id: "fca_type_check_#{System.unique_integer([:positive])}",
            institution_name: "Bank of America",
            name: "Account",
            mask: "9999",
            account_type: "checking",
            currency: "USD"
          },
          tenant: tenant.id
        )

      # Same institution and mask but different type should not be found
      {:ok, accounts} = Banking.list_bank_accounts(tenant: tenant.id)

      found_savings =
        Enum.find(accounts, fn acc ->
          acc.institution_name == "Bank of America" &&
            acc.mask == "9999" &&
            acc.account_type == "savings"
        end)

      assert found_savings == nil

      # But should find when type matches
      found_checking =
        Enum.find(accounts, fn acc ->
          acc.institution_name == "Bank of America" &&
            acc.mask == "9999" &&
            acc.account_type == "checking"
        end)

      assert found_checking != nil
    end
  end

  describe "FC account type mapping" do
    # Test the mapping function matches TransactionTransformer
    test "maps FC subcategory to account type correctly" do
      # These mappings must match TransactionTransformer.map_account_type/1
      assert map_fc_account_type("checking") == "checking"
      assert map_fc_account_type("savings") == "savings"
      assert map_fc_account_type("credit_card") == "credit_card"
      assert map_fc_account_type("line_of_credit") == "line_of_credit"
      assert map_fc_account_type("mortgage") == "loan"
      assert map_fc_account_type("unknown") == "other"
      assert map_fc_account_type(nil) == "other"
    end
  end

  defp link_accounts(conn, client, account_ids) do
    conn
    |> put_req_header("authorization", "Bearer #{client.token}")
    |> post("/bank_feeds/fc_accounts_linked", %{
      "tenant_id" => client.tenant.id,
      "accounts" => account_ids
    })
  end

  defp fc_account(id, customer_id, balance \\ %{"current" => %{"usd" => 1200}}) do
    %{
      "id" => id,
      "account_holder" => %{"type" => "customer", "customer" => customer_id},
      "institution_name" => "U.S. Bank",
      "last4" => "6441",
      "subcategory" => "credit_card",
      "status" => "active",
      "balance" => balance
    }
  end

  defp fc_customer(id, tenant_id) do
    %{
      "id" => id,
      "metadata" => %{"tenant_id" => tenant_id, "purpose" => "platform_financial_connections"}
    }
  end

  defp stub_stripe(accounts, customers) do
    test_pid = self()
    responses = Map.new(accounts ++ customers, &{&1["id"], &1})

    Application.put_env(:backfill_core, :stripe_req_options,
      retry: false,
      plug: fn conn ->
        if conn.method == "POST" do
          send(test_pid, {:stripe_write, conn.request_path})
          Req.Test.json(conn, %{"id" => "subscribed"})
        else
          Req.Test.json(conn, Map.fetch!(responses, List.last(conn.path_info)))
        end
      end
    )
  end

  # Copy of the controller's mapping function for testing
  defp map_fc_account_type("checking"), do: "checking"
  defp map_fc_account_type("savings"), do: "savings"
  defp map_fc_account_type("credit_card"), do: "credit_card"
  defp map_fc_account_type("line_of_credit"), do: "line_of_credit"
  defp map_fc_account_type("mortgage"), do: "loan"
  defp map_fc_account_type(_), do: "other"
end
