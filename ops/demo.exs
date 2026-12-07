# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ops.Demo do
  @moduledoc "Install Wavelength Labs from the operator's release bundle."

  import Ecto.Query

  alias Backfill.Accounts.User
  alias Backfill.COA.Templates
  alias Backfill.Domains.{Finance, Ledger, Platform}

  alias Backfill.Inbound.Finance.{
    ExpenseWorkflow,
    InvoiceWorkflow,
    SalesReceiptWorkflow,
    VendorBillWorkflow
  }

  alias Backfill.Provenance.{MutationContext, MutationEventContext}
  alias Backfill.Repo
  alias Backfill.Resources.{Tenant, TenantConnection, TenantUser}

  @slug "wavelength-labs-demo"
  @customers [
    {"Beacon Cartography", "Map interface research", "4200.00"},
    {"Tidepool Instruments", "Instrument dashboard design", "6850.00"},
    {"Cedarline Transit", "Rider app accessibility review", "3125.00"}
  ]
  @vendors [
    {"Orbit Compute", "Hosted research environment", "Software", "248.00"},
    {"Fieldwork Studio", "Usability study recruiting", "Contract services", "875.00"},
    {"Paper Kite Press", "Prototype field guides", "Office supplies", "164.50"}
  ]

  # Hourly client engagements and recurring supplier charges for the extended history.
  @engagements [
    {"Estuary Robotics", "Motion console design", 165},
    {"Aster Health", "Patient portal usability testing", 145},
    {"Bluejay Rail", "Station wayfinding", 135},
    {"Copper Finch Energy", "Installer app prototyping", 155},
    {"Juniper Archive", "Collections search", 125},
    {"Loam Cooperative", "Harvest planning tools", 130},
    {"Morrow Audio", "Mixer accessibility audit", 175},
    {"North Pier Marine", "Fleet telemetry", 160},
    {"Parallax Optics", "Lens calibration interface", 180},
    {"Saltmarsh Ecology", "Field survey workflow", 140},
    {"Signal House", "Broadcast scheduling", 150},
    {"Winterlight Maps", "Trail map cartography", 135}
  ]
  @suppliers [
    {"Harbor Works", "Studio lease", "Rent & Lease", 3200},
    {"Quartz Hosting", "Compute and storage", "Software & Subscriptions", 460},
    {"Pond Street Research", "Participant interviews", "Legal & Professional Fees", 1250},
    {"Almanac Print", "Field kit printing", "Office Supplies & Expenses", 320},
    {"Elm Mutual", "Liability coverage", "Insurance", 245},
    {"Kestrel Travel", "Client site visits", "Travel & Meals", 680},
    {"Half Moon Media", "Campaign creative", "Marketing & Advertising", 850},
    {"Topaz Counsel", "Contract review", "Legal & Professional Fees", 1100},
    {"Mesa Systems", "Prototype testing tools", "Software & Subscriptions", 190},
    {"Pine Mill Supply", "Lab consumables", "Office Supplies & Expenses", 215},
    {"Mica Events", "Research showcase", "Marketing & Advertising", 540},
    {"Sunward Transit", "Regional rail tickets", "Travel & Meals", 155}
  ]
  @history_months 18
  @dataset_version 2

  def install(email) do
    {:ok, status} =
      Ash.transact(
        Tenant,
        fn ->
          # A second operator may be using another copy of the launcher.
          Repo.query!("SELECT pg_advisory_xact_lock(hashtext('backfill.ops.demo'))")

          owners =
            from(u in User, where: u.is_system_admin and is_nil(u.deactivated_at), limit: 2)

          owners = if email, do: where(owners, [u], u.email == ^email), else: owners

          case Repo.all(owners) do
            [owner] -> install_for(owner)
            [] -> :owner_missing
            _multiple -> :choose_owner
          end
        end,
        timeout: 300_000
      )

    status
  end

  defp install_for(owner) do
    existing =
      Repo.with_cross_tenant_lookup(fn -> Repo.get_by(Tenant, slug: @slug) end)

    # PostgreSQL checks reciprocal canonical versions at commit, under this tenant's RLS.
    tenant_id = if existing, do: existing.id, else: Ecto.UUID.generate()
    Repo.put_tenant(tenant_id)

    if existing do
      update_existing(existing, owner)
    else
      create_company(owner, tenant_id)
    end
  end

  defp update_existing(tenant, owner) do
    marker =
      Repo.get_by(TenantConnection, tenant_id: tenant.id, connector: "demo", connection_id: @slug)

    membership =
      Repo.get_by(TenantUser,
        tenant_id: tenant.id,
        user_id: owner.id,
        role: :admin,
        invite_status: :accepted
      )

    cond do
      is_nil(marker) or is_nil(membership) ->
        :occupied

      Map.get(marker.config, "wavelength_dataset_version", 1) >= @dataset_version ->
        :existing

      true ->
        accounts = Ledger.list_canonical_accounts!(tenant: tenant.id, authorize?: false)
        populate(tenant, marker, accounts, include_preview?: false)
        :expanded
    end
  end

  defp create_company(owner, tenant_id) do
    Repo.with_tenant(tenant_id, fn ->
      tenant =
        Platform.create_tenant!(
          %{
            id: tenant_id,
            name: "Wavelength Labs",
            slug: @slug,
            country: "US",
            functional_currency: "USD",
            posting_mode: :auto_post,
            coa_template: :services,
            digest_settings: %{"daily_enabled" => false, "weekly_enabled" => false}
          },
          tenant: tenant_id,
          authorize?: false
        )

      {:ok, accounts} = Templates.apply_template(tenant.id, "services")

      conn =
        Platform.create_connection!(
          %{
            connector: "demo",
            connection_id: @slug,
            label: "Wavelength sample books",
            enabled: false
          },
          tenant: tenant_id,
          authorize?: false
        )

      populate(tenant, conn, accounts, include_preview?: true)

      Platform.update_tenant!(
        tenant,
        %{onboarding_step: :complete, onboarding_completed_at: DateTime.utc_now()},
        tenant: tenant_id,
        authorize?: false
      )

      Platform.create_tenant_user!(%{user_id: owner.id, tenant_id: tenant_id, role: :admin},
        tenant: tenant_id,
        authorize?: false
      )

      :created
    end)
  end

  defp populate(tenant, connection, accounts, opts) do
    today = Date.utc_today()
    slots = Map.new(accounts, &{&1.slot, &1.id})
    revenue = Map.fetch!(slots, "revenue")
    expense = Map.fetch!(slots, "expense")

    if opts[:include_preview?] do
      # These parties and documents already exist on installations of the original demo.
      for {{name, service, amount}, index} <- Enum.with_index(@customers) do
        customer = create_customer!(tenant, connection, name, "client-#{index + 1}")

        lines = [
          %{
            "line_key" => "workshop",
            "description" => "On-site discovery workshop",
            "amount" => "1850.00",
            "account_id" => revenue
          }
        ]

        sale!(
          tenant,
          customer,
          :receipt,
          "WL-SR-#{310 + index}",
          Date.add(today, -12 * index),
          lines
        )

        for cycle <- 0..2 do
          date = Date.add(today, -(cycle * 28 + index * 3))

          lines = [
            %{
              "line_key" => "service",
              "description" => service,
              "amount" => amount,
              "account_id" => revenue
            }
          ]

          sale!(tenant, customer, :invoice, "WL-#{1020 - cycle * 3 + index}", date, lines)
        end
      end

      for {{name, description, category, amount}, index} <- Enum.with_index(@vendors) do
        vendor = create_vendor!(tenant, connection, name, "supplier-#{index + 1}")
        line = purchase_line(description, category, expense, amount)

        for cycle <- 0..2 do
          date = Date.add(today, -(cycle * 28 + index * 4))
          purchase!(tenant, vendor, :expense, "WL-EXP-#{120 - cycle * 3 + index}", date, line)
        end
      end
    end

    record_client_history(tenant, connection, today, revenue)

    record_supplier_history(
      tenant,
      connection,
      today,
      Map.new(accounts, &{&1.name, &1.id}),
      expense
    )

    Platform.update_connection!(
      connection,
      %{config: Map.put(connection.config, "wavelength_dataset_version", @dataset_version)},
      tenant: tenant.id,
      authorize?: false
    )
  end

  defp record_client_history(tenant, connection, today, revenue_id) do
    for {{name, service, rate}, index} <- Enum.with_index(@engagements, 1) do
      customer = create_customer!(tenant, connection, name, "engagement-#{index}")

      for month <- 0..(@history_months - 1) do
        date = activity_date(today, month, index)
        delivery_hours = 8 + rem(index * 5 + month * 7, 28)

        lines =
          for {key, description, hours} <- [
                {"delivery", service, delivery_hours},
                {"review", "Design review and handoff", 2}
              ] do
            %{
              "line_key" => key,
              "description" => description,
              "quantity" => to_string(hours),
              "unit_amount" => to_string(rate),
              "amount" => to_string(hours * rate),
              "account_id" => revenue_id
            }
          end

        # Recent projects include open invoices on terms. Earlier sales were paid on delivery.
        kind = if month < 3 and rem(index + month, 3) != 0, do: :invoice, else: :receipt
        sale!(tenant, customer, kind, "WL-S-#{date}-#{index}", date, lines)
      end
    end
  end

  defp record_supplier_history(tenant, connection, today, accounts_by_name, fallback_expense) do
    for {{name, description, category, base}, index} <- Enum.with_index(@suppliers, 1) do
      vendor = create_vendor!(tenant, connection, name, "supplier-history-#{index}")
      account_id = Map.get(accounts_by_name, category, fallback_expense)

      for month <- 0..(@history_months - 1) do
        date = activity_date(today, month, index + length(@engagements))
        # Rent and insurance recur at fixed rates. Usage and project costs fluctuate.
        percent =
          if category in ["Rent & Lease", "Insurance"],
            do: 100,
            else: 85 + rem(index * 7 + month * 9, 36)

        amount = base |> Decimal.mult(percent) |> Decimal.div(100) |> Decimal.to_string(:normal)
        kind = if month < 3 and rem(index + month, 2) == 0, do: :bill, else: :expense

        purchase!(
          tenant,
          vendor,
          kind,
          "WL-P-#{date}-#{index}",
          date,
          purchase_line(description, category, account_id, amount)
        )
      end
    end
  end

  defp create_customer!(tenant, connection, name, source_id) do
    Finance.create_canonical_customer!(
      %{
        tenant_id: tenant.id,
        canonical: %{
          "source_system" => "manual",
          "source_id" => source_id,
          "connection_id" => connection.id,
          "name" => name,
          "currency" => "USD"
        }
      },
      tenant: tenant.id,
      authorize?: false
    )
  end

  defp create_vendor!(tenant, connection, name, source_id) do
    Ledger.create_canonical_vendor!(
      %{
        tenant_id: tenant.id,
        connection_id: connection.id,
        source_system: "manual",
        source_id: source_id,
        name: name,
        currency: "USD"
      },
      tenant: tenant.id,
      authorize?: false
    )
  end

  defp sale!(tenant, customer, kind, number, date, lines) do
    total =
      Enum.reduce(lines, Decimal.new(0), fn line, subtotal ->
        Decimal.add(subtotal, line["amount"])
      end)

    common = %{
      "connection_id" => customer.connection_id,
      "customer_id" => customer.id,
      "customer_name" => customer.name,
      "currency" => "USD",
      "document_number" => number,
      "total_amount" => Decimal.to_string(total, :normal)
    }

    case kind do
      :invoice ->
        invoice =
          Map.merge(common, %{
            "invoice_id" => number,
            "document_date" => Date.to_iso8601(date),
            "issued_at" => "#{date}T12:00:00Z",
            "due_at" => "#{Date.add(date, 30)}T12:00:00Z",
            "lines" => lines
          })

        {:ok, _} =
          InvoiceWorkflow.process(
            tenant,
            %{"document_type" => "invoice", "payload" => invoice},
            workflow_opts(tenant, "invoice", number)
          )

      :receipt ->
        receipt =
          Map.merge(common, %{
            "receipt_id" => number,
            "receipt_date" => Date.to_iso8601(date),
            "status" => "approved",
            "line_items" => lines
          })

        {:ok, _} =
          SalesReceiptWorkflow.process(
            tenant,
            receipt,
            workflow_opts(tenant, "sales_receipt", number)
          )
    end
  end

  defp purchase_line(description, category, account_id, amount) do
    %{description: description, category: category, account_id: account_id, amount: amount}
  end

  defp purchase!(tenant, vendor, kind, number, date, item) do
    common = %{
      "connection_id" => vendor.connection_id,
      "vendor_id" => vendor.id,
      "vendor_name" => vendor.name,
      "currency" => "USD",
      "status" => "approved"
    }

    line = %{
      "line_key" => "purchase",
      "description" => item.description,
      "amount" => item.amount,
      "account_id" => item.account_id,
      "expense_account_id" => item.account_id
    }

    case kind do
      :bill ->
        bill =
          Map.merge(common, %{
            "bill_id" => number,
            "bill_date" => Date.to_iso8601(date),
            "due_date" => Date.to_iso8601(Date.add(date, 30)),
            "total_amount" => item.amount,
            "lines" => [line]
          })

        {:ok, _} =
          VendorBillWorkflow.process(tenant, bill, workflow_opts(tenant, "vendor_bill", number))

      :expense ->
        expense =
          Map.merge(common, %{
            "expense_id" => number,
            "expense_date" => Date.to_iso8601(date),
            "amount" => item.amount,
            "description" => item.description,
            "category" => item.category,
            "expense_account_id" => item.account_id,
            "line_items" => [line]
          })

        {:ok, _} =
          ExpenseWorkflow.process(
            tenant,
            %{"document_type" => "expense", "payload" => expense},
            workflow_opts(tenant, "expense", number)
          )
    end
  end

  defp activity_date(today, months_ago, index) do
    month = Date.shift(today, month: -months_ago)
    last_day = if months_ago == 0, do: today.day, else: Date.days_in_month(month)
    Date.new!(month.year, month.month, 1 + rem(index * 7 + months_ago * 3, last_day))
  end

  defp workflow_opts(tenant, type, number) do
    ctx =
      MutationContext.for_system(tenant.id,
        executor_id: "backfill.ops.demo",
        executor_version: to_string(@dataset_version),
        executor_digest: "wavelength-v#{@dataset_version}",
        idempotency_scope: "ops.demo",
        idempotency_key: number
      )

    event =
      MutationEventContext.new!(ctx,
        group_ordinal: 1,
        event_idempotency_scope: "#{ctx.idempotency_scope}:#{type}",
        event_idempotency_key: number,
        accepted_at: ctx.accepted_at
      )

    [
      mutation_context: ctx,
      mutation_event: event,
      finalize_mutation_group?: true,
      default_connection?: false,
      reactor_async?: false,
      quarantine?: false,
      workflow_tracking?: false
    ]
  end
end
