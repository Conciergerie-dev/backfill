# Explicit synthetic workload for the isolated installation rehearsal only.
# Run through release RPC after creating the synthetic owner and company.
user = Backfill.Accounts.get_user_by_email("owner@example.com")
{:ok, tenant} = Backfill.Tenants.get_tenant(user.default_tenant_id)
true = tenant.name == "Synthetic Books"
{:ok, membership} = Backfill.Accounts.get_tenant_user_for_user_and_tenant(user.id, tenant.id)
actor = Backfill.Actor.new(user, tenant, membership)
{:ok, _accounts} = Backfill.COA.Templates.apply_template(tenant.id, "services", actor: actor)

{:ok, tenant} =
  Backfill.Tenants.update_tenant(
    tenant,
    %{onboarding_step: :complete, onboarding_completed_at: DateTime.utc_now()},
    actor: actor
  )

connection_id = Backfill.Platform.ConnectionDefaults.ensure_api_connection_id!(tenant)

# Keep one posting account uncoded: ledger identity must survive by UUID.
accounts = Backfill.Domains.Ledger.list_canonical_accounts!(tenant: tenant.id, actor: actor)
receivable = Enum.find(accounts, &(&1.slot == "ar"))

receivable =
  Backfill.Domains.Ledger.update_canonical_account!(receivable, %{code: nil},
    tenant: tenant.id,
    actor: actor
  )

cursor =
  Backfill.Domains.Import.create_sync_cursor!(
    %{
      connector: "qualification",
      connection_id: connection_id,
      stream: "invoices",
      cursor_value: "synthetic-cursor-20",
      state: %{"page" => 2}
    },
    tenant: tenant.id,
    actor: actor
  )

{elapsed, documents} =
  :timer.tc(fn ->
    for index <- 1..20 do
      payload = %{
        "invoice_id" => "synthetic-invoice-#{index}",
        "connection_id" => connection_id,
        "currency" => "USD",
        "total_amount" => "120.00",
        "issued_at" => "2026-06-15T12:00:00Z",
        "lines" => [%{"amount" => "120.00", "description" => "Synthetic consulting services"}]
      }

      {:ok, result} =
        Backfill.Inbound.Finance.InvoiceWorkflow.process(
          tenant,
          %{"document_type" => "invoice", "payload" => payload},
          default_connection?: false
        )

      result.document_id
    end
  end)

{:ok, _secret} =
  Backfill.Secrets.create_secret(
    %{
      tenant_id: tenant.id,
      connector: "qualification",
      name: "synthetic",
      encrypted_value: "synthetic-value-for-restore"
    },
    actor: actor
  )

{:ok, receipt} =
  Backfill.Storage.put_attachment(tenant.id, hd(documents), "receipt.txt", "synthetic receipt\n")

{:ok, _upload} =
  Backfill.Storage.put_upload(
    tenant.id,
    Ecto.UUID.generate(),
    "source.csv",
    "date,amount\n2026-06-15,120\n"
  )

{:ok, _pdf} =
  Backfill.Storage.put_pdf(
    tenant.id,
    "invoice",
    hd(documents),
    "%PDF-1.4\n% synthetic storage fixture\n"
  )

BackfillWeb.ExportPath.write_export_file!(
  tenant.id,
  "qualification.csv",
  "description,amount\nSynthetic services,2400\n"
)

download_controller = BackfillWeb.StorageDownloadController
Code.ensure_loaded!(download_controller)

# Current releases require the independently known tenant. Supported upgrade
# origins may still expose only the old three-argument helper; that compatibility
# branch receives only the synthetic key written for this tenant above.
url =
  if function_exported?(download_controller, :attachment_download_url, 4) do
    download_controller.attachment_download_url(receipt.key, tenant.id, "receipt.txt", "text/plain")
  else
    download_controller.attachment_download_url(receipt.key, "receipt.txt", "text/plain")
  end

true = is_binary(url)

File.write!(
  "/data/qualification.json",
  Jason.encode!(%{
    tenant_id: tenant.id,
    uncoded_account_id: receivable.id,
    cursor_id: cursor.id,
    invoices: length(documents),
    import_microseconds: elapsed,
    attachment_url: url
  })
)

IO.puts(
  "Synthetic workload: #{length(documents)} canonical invoices imported in #{elapsed} microseconds; encrypted secret and four file types stored."
)
