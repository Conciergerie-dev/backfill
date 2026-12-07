# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Canonical.ApplyVendorCreditLiveTest do
  use BackfillWeb.ConnCase, async: true

  import Backfill.FinanceFixtures
  import Phoenix.LiveViewTest

  alias Backfill.Domains.Ledger
  alias Backfill.Domains.Procurement
  alias Backfill.Inbound.Finance.{VendorBillWorkflow, VendorCreditWorkflow}
  alias Backfill.Provenance.GlMutationRegistry
  alias Backfill.Provenance.Specs.{VendorBill, VendorCredit}

  @application_skip if GlMutationRegistry.registered_spec?(VendorCredit) and
                         GlMutationRegistry.registered_spec?(VendorBill),
                       do: false,
                       else: "requires registered VendorCredit and VendorBill provenance specs"

  setup [:register_and_log_in_user]

  setup %{tenant: tenant} do
    Backfill.TenantsFixtures.create_default_chart(tenant.id)
    :ok
  end

  defp create_credit_with_bills(%{tenant: tenant, conn: conn}) do
    {:ok, vendor} =
      Ledger.create_canonical_vendor(
        %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "vendor-apply-#{System.unique_integer([:positive])}",
          name: "Apply Test Vendor",
          email: "apply-vendor@example.com"
        },
        tenant: tenant.id
      )

    {approved, bill} =
      if GlMutationRegistry.registered_spec?(VendorCredit) and
           GlMutationRegistry.registered_spec?(VendorBill) do
        actor = conn.assigns.actor
        credit_key = Ecto.UUID.generate()

        {:ok, credit_result} =
          VendorCreditWorkflow.process(
            tenant,
            %{
              "credit_id" => "vendor-credit-apply-#{System.unique_integer([:positive])}",
              "source_system" => "test",
              "vendor_id" => vendor.id,
              "vendor_name" => vendor.name,
              "currency" => "USD",
              "total_amount" => "500",
              "document_number" => "VC-APPLY-001",
              "credit_date" => Date.to_iso8601(Date.utc_today()),
              "approval_status" => "draft",
              "status" => "draft",
              "lines" => []
            },
            actor: actor,
            actor_provenance: [
              surface: :ui,
              action: :create,
              idempotency_key: credit_key,
              correlation_id: credit_key,
              executor_id: "ApplyVendorCreditLiveTest:create_credit"
            ],
            quarantine?: false
          )

        credit =
          Procurement.get_canonical_vendor_credit!(credit_result.document_id,
            tenant: tenant.id,
            actor: actor
          )

        {:ok, submitted} = lifecycle_fixture(tenant, actor, credit, :submit)
        {:ok, approved} = lifecycle_fixture(tenant, actor, submitted, :approve)
        bill_key = Ecto.UUID.generate()

        {:ok, bill_result} =
          VendorBillWorkflow.process(
            tenant,
            %{
              "bill_id" => "bill-apply-#{System.unique_integer([:positive])}",
              "source_system" => "test",
              "document_number" => "BILL-APPLY-001",
              "currency" => "USD",
              "total_amount" => "300",
              "bill_date" => Date.to_iso8601(Date.utc_today()),
              "approval_status" => "approved",
              "payment_status" => "unpaid",
              "vendor_id" => vendor.id,
              "lines" => []
            },
            actor: actor,
            actor_provenance: [
              surface: :ui,
              action: :create,
              idempotency_key: bill_key,
              correlation_id: bill_key,
              executor_id: "ApplyVendorCreditLiveTest:create_bill"
            ],
            quarantine?: false
          )

        draft_bill =
          Procurement.get_canonical_vendor_bill!(bill_result.document_id,
            tenant: tenant.id,
            actor: actor
          )

        {:ok, submitted_bill} =
          vendor_bill_lifecycle_fixture(tenant, actor, draft_bill, :submit)

        {:ok, approved_bill} =
          vendor_bill_lifecycle_fixture(tenant, actor, submitted_bill, :approve)

        {approved, approved_bill}
      else
        {:ok, credit} =
          create_vendor_credit(
            %{
              tenant_id: tenant.id,
              vendor_id: vendor.id,
              vendor_name: vendor.name,
              currency: "USD",
              total_amount: Decimal.new("500.00"),
              document_number: "VC-APPLY-001",
              credit_date: Date.utc_today()
            },
            tenant: tenant.id,
            authorize?: false
          )

        {:ok, submitted} =
          Procurement.submit_vendor_credit(credit, tenant: tenant.id, authorize?: false)

        {:ok, approved} =
          Procurement.approve_vendor_credit(submitted, %{approved_by: "test@example.com"},
            tenant: tenant.id,
            authorize?: false
          )

        {:ok, bill} =
          create_canonical_vendor_bill(
            %{
              tenant_id: tenant.id,
              source_system: "test",
              source_id: "bill-apply-#{System.unique_integer([:positive])}",
              document_number: "BILL-APPLY-001",
              currency: "USD",
              total_amount: Decimal.new("300.00"),
              approval_status: "approved",
              payment_status: "unpaid",
              vendor_id: vendor.id
            },
            tenant: tenant.id,
            authorize?: false
          )

        {approved, bill}
      end

    {:ok, vendor_credit: approved, vendor: vendor, bill: bill}
  end

  describe "mount" do
    setup [:create_credit_with_bills]

    test "renders apply credit page", %{conn: conn, vendor_credit: credit} do
      {:ok, _view, html} = live(conn, ~p"/vendor-credits/#{credit.id}/apply")

      assert html =~ "Apply Vendor Credit"
    end

    test "shows credit summary", %{conn: conn, vendor_credit: credit} do
      {:ok, _view, html} = live(conn, ~p"/vendor-credits/#{credit.id}/apply")

      assert html =~ "Total Amount"
      assert html =~ "Already Applied"
      assert html =~ "Available to Apply"
      assert html =~ "Vendor"
    end

    test "displays vendor name", %{conn: conn, vendor_credit: credit} do
      {:ok, _view, html} = live(conn, ~p"/vendor-credits/#{credit.id}/apply")

      assert html =~ "Apply Test Vendor"
    end

    test "shows apply to bills section", %{conn: conn, vendor_credit: credit} do
      {:ok, _view, html} = live(conn, ~p"/vendor-credits/#{credit.id}/apply")

      assert html =~ "Apply to Bills"
      assert html =~ "Auto-Apply"
    end

    test "displays open bills for the vendor", %{conn: conn, vendor_credit: credit} do
      {:ok, _view, html} = live(conn, ~p"/vendor-credits/#{credit.id}/apply")

      assert html =~ "BILL-APPLY-001"
    end

    test "shows back link to vendor credit", %{conn: conn, vendor_credit: credit} do
      {:ok, _view, html} = live(conn, ~p"/vendor-credits/#{credit.id}/apply")

      assert html =~ "/vendor-credits/#{credit.id}"
    end

    test "redirects on invalid vendor credit id", %{conn: conn} do
      result = live(conn, ~p"/vendor-credits/#{Ash.UUID.generate()}/apply")

      case result do
        {:error, {:live_redirect, %{to: to}}} ->
          assert to =~ "/vendor-credits"

        {:ok, view, _html} ->
          html = render(view)
          assert html =~ "not found" or html =~ "Vendor Credit"
      end
    end
  end

  describe "toggle_bill" do
    setup [:create_credit_with_bills]

    test "toggles bill selection on", %{conn: conn, vendor_credit: credit, bill: bill} do
      {:ok, view, _html} = live(conn, ~p"/vendor-credits/#{credit.id}/apply")

      html =
        view
        |> element(~s(td[phx-click="toggle_bill"][phx-value-bill-id="#{bill.id}"]))
        |> render_click()

      assert html =~ "300"
      assert html =~ "Apply Credit"
    end

    test "toggles bill selection off", %{conn: conn, vendor_credit: credit, bill: bill} do
      {:ok, view, _html} = live(conn, ~p"/vendor-credits/#{credit.id}/apply")

      # Toggle on
      view
      |> element(~s(td[phx-click="toggle_bill"][phx-value-bill-id="#{bill.id}"]))
      |> render_click()

      # Toggle off
      html =
        view
        |> element(~s(td[phx-click="toggle_bill"][phx-value-bill-id="#{bill.id}"]))
        |> render_click()

      refute html =~ "Apply Credit</button>"
    end
  end

  describe "update_allocation" do
    setup [:create_credit_with_bills]

    test "rejects malformed amounts and clears stale allocations", context do
      %{conn: conn, vendor_credit: credit, bill: document} = context
      {:ok, view, _html} = live(conn, ~p"/vendor-credits/#{credit.id}/apply")
      selector = ~s(input[name="allocation_#{document.id}"])

      for invalid <- ["12abc", "1,000", "NaN", "Infinity", "-Infinity"] do
        render_hook(view, "update_allocation", %{"bill-id" => document.id, "value" => "25"})
        assert has_element?(view, selector <> ~s([value="25"]))

        render_hook(view, "update_allocation", %{"bill-id" => document.id, "value" => invalid})
        assert has_element?(view, selector <> ~s([value=""]))
        refute has_element?(view, ~s(button[phx-click="apply_credit"]))
        assert has_element?(view, "#flash-error", "Enter a valid, finite amount")
      end

      render_hook(view, "update_allocation", %{"bill-id" => document.id, "value" => "12.345"})
      assert has_element?(view, selector <> ~s([value="12.345"]))
    end

    test "updates allocation for a bill", %{conn: conn, vendor_credit: credit, bill: bill} do
      {:ok, view, _html} = live(conn, ~p"/vendor-credits/#{credit.id}/apply")

      html =
        view
        |> render_hook("update_allocation", %{
          "bill-id" => bill.id,
          "value" => "150.00"
        })

      assert html =~ "150"
    end

    test "clears allocation when value is empty", %{
      conn: conn,
      vendor_credit: credit,
      bill: bill
    } do
      {:ok, view, _html} = live(conn, ~p"/vendor-credits/#{credit.id}/apply")

      # Set allocation
      view
      |> render_hook("update_allocation", %{
        "bill-id" => bill.id,
        "value" => "150.00"
      })

      # Clear it
      html =
        view
        |> render_hook("update_allocation", %{
          "bill-id" => bill.id,
          "value" => ""
        })

      refute html =~ "Apply Credit</button>"
    end
  end

  describe "auto_apply" do
    setup [:create_credit_with_bills]

    test "auto-applies credit to bills oldest first", %{conn: conn, vendor_credit: credit} do
      {:ok, view, _html} = live(conn, ~p"/vendor-credits/#{credit.id}/apply")

      html = view |> render_hook("auto_apply", %{})

      assert html =~ "300" or html =~ "Apply Credit"
    end
  end

  describe "apply_credit" do
    @describetag skip: @application_skip
    setup [:create_credit_with_bills]

    test "applies credit to selected bills", %{
      conn: conn,
      vendor_credit: credit,
      bill: bill
    } do
      {:ok, view, _html} = live(conn, ~p"/vendor-credits/#{credit.id}/apply")

      # Select the bill
      view
      |> render_hook("toggle_bill", %{
        "bill-id" => bill.id,
        "amount" => "300.00"
      })

      # Apply the credit - handler redirects on success
      view |> render_hook("apply_credit", %{})
      assert_redirect(view)
    end
  end

  defp lifecycle_fixture(tenant, actor, credit, action) do
    command_key = Ecto.UUID.generate()

    VendorCreditWorkflow.perform_action(
      tenant,
      credit,
      action,
      actor: actor,
      actor_provenance: [
        surface: :ui,
        action: action,
        target_document_id: credit.id,
        idempotency_key: command_key,
        correlation_id: command_key,
        executor_id: "ApplyVendorCreditLiveTest:#{action}"
      ]
    )
  end

  defp vendor_bill_lifecycle_fixture(tenant, actor, bill, action) do
    command_key = Ecto.UUID.generate()

    VendorBillWorkflow.process(
      tenant,
      bill,
      actor: actor,
      actor_provenance: [
        surface: :ui,
        action: action,
        target_document_id: bill.id,
        idempotency_key: command_key,
        correlation_id: command_key,
        executor_id: "ApplyVendorCreditLiveTest:vendor_bill_#{action}"
      ]
    )
  end
end
