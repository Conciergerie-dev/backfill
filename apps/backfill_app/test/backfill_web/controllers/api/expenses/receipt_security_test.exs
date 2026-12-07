# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Expenses.ReceiptSecurityTest do
  use BackfillWeb.ConnCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Backfill.ApiClientsFixtures

  alias Backfill.Domains.Finance
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Test.TenantRecords
  alias BackfillWeb.StorageDownloadController

  setup do
    previous_config =
      for key <- [:storage_backend, :local_storage_path],
          do: {key, Application.get_env(:backfill_core, key)}

    storage_path =
      Path.join(
        System.tmp_dir!(),
        "backfill-receipt-security-#{System.unique_integer([:positive])}"
      )

    Application.put_env(:backfill_core, :storage_backend, :local)
    Application.put_env(:backfill_core, :local_storage_path, storage_path)

    on_exit(fn ->
      Enum.each(previous_config, fn
        {key, nil} -> Application.delete_env(:backfill_core, key)
        {key, value} -> Application.put_env(:backfill_core, key, value)
      end)

      File.rm_rf!(storage_path)
    end)

    client = api_client_fixture()
    other_client = api_client_fixture()
    expense = create_expense_with_receipt!(client, "own receipt")
    other_expense = create_expense_with_receipt!(other_client, "foreign receipt")

    %{client: client, expense: expense, other_expense: other_expense}
  end

  test "POST rejects a supplied receipt storage path before recording an expense", %{
    conn: conn,
    client: client,
    other_expense: other_expense
  } do
    previous_versions = version_count(client.tenant.id)

    rejected =
      conn
      |> bearer_auth(client)
      |> post("/v1/expenses", %{
        "amount" => "99.00",
        "currency" => "USD",
        "expense_date" => "2026-04-02",
        "receipt_storage_path" => other_expense.receipt_storage_path
      })

    assert %{"code" => "bad_request", "message" => message} = json_response(rejected, 400)
    assert message =~ "POST /v1/attachments"
    assert version_count(client.tenant.id) == previous_versions
  end

  test "PUT cannot replace a receipt by supplying any raw storage path", %{
    client: client,
    expense: expense,
    other_expense: other_expense
  } do
    previous_versions = version_count(client.tenant.id)

    for key <- [other_expense.receipt_storage_path, expense.receipt_storage_path, nil] do
      rejected =
        build_conn()
        |> bearer_auth(client)
        |> put("/v1/expenses/#{expense.id}", %{
          "amount" => "999.00",
          "receipt_storage_path" => key
        })

      assert %{"code" => "bad_request"} = json_response(rejected, 400)
    end

    current = Finance.get_expense!(expense.id, tenant: client.tenant.id, authorize?: false)
    assert current.receipt_storage_path == expense.receipt_storage_path
    assert Decimal.equal?(current.amount, expense.amount)
    assert version_count(client.tenant.id) == previous_versions

    assert is_nil(
             StorageDownloadController.attachment_download_url(
               other_expense.receipt_storage_path,
               client.tenant.id
             )
           )

    url =
      StorageDownloadController.attachment_download_url(
        current.receipt_storage_path,
        client.tenant.id,
        current.receipt_filename,
        current.receipt_content_type
      )

    download_conn = build_conn() |> Map.put(:host, "www.example.com") |> get(url)
    assert response(download_conn, 200) == "%PDF-1.4 own receipt"
  end

  defp create_expense_with_receipt!(client, contents) do
    expense_id =
      build_conn()
      |> bearer_auth(client)
      |> post("/v1/expenses", %{
        "amount" => "75.00",
        "currency" => "USD",
        "expense_date" => "2026-04-02"
      })
      |> json_response(201)
      |> Map.fetch!("id")

    created =
      build_conn()
      |> bearer_auth(client)
      |> post("/v1/attachments", %{
        "record_type" => "expense",
        "record_id" => expense_id,
        "filename" => "receipt.pdf",
        "content_type" => "application/pdf",
        "base64_content" => Base.encode64("%PDF-1.4 " <> contents)
      })
      |> json_response(201)

    assert created["data"]["filename"] == "receipt.pdf"
    Finance.get_expense!(expense_id, tenant: client.tenant.id, authorize?: false)
  end

  defp version_count(tenant_id) do
    TenantRecords.count(tenant_id, CanonicalVersion)
  end

  defp bearer_auth(conn, client) do
    conn
    |> put_req_header("authorization", "Bearer #{client.token}")
    |> put_req_header("content-type", "application/json")
  end
end
