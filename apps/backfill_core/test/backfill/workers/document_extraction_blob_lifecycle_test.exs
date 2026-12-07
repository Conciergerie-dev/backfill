# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.DocumentExtractionBlobLifecycleTest do
  use Backfill.DataCase, async: false

  alias Backfill.{AccountsFixtures, Actor}
  alias Backfill.Domains.{Import, Inbox, Ledger}
  alias Backfill.Inbox.DocumentApproval
  alias Backfill.Storage
  alias Backfill.TenantsFixtures
  alias Backfill.Uploads.TempFiles
  alias Backfill.Workers.DocumentExtractionWorker

  setup {Req.Test, :verify_on_exit!}

  setup do
    app_keys = [
      {:backfill_core, :storage_backend},
      {:backfill_core, :storage_req_options},
      {:backfill, Backfill.AnthropicClient}
    ]

    previous_apps =
      Enum.map(app_keys, fn {app, key} -> {app, key, Application.fetch_env(app, key)} end)

    env_keys = ~w(STORAGE_BUCKET SPACES_ENDPOINT SPACES_REGION SPACES_KEY SPACES_SECRET)
    previous_env = Enum.map(env_keys, &{&1, System.get_env(&1)})

    Application.put_env(:backfill_core, :storage_backend, :s3)
    Application.put_env(:backfill_core, :storage_req_options, plug: {Req.Test, :privacy_s3_stub})

    Application.put_env(:backfill, Backfill.AnthropicClient,
      api_key: "synthetic-extraction-key",
      req_options: [plug: {Req.Test, :privacy_extractor_stub}]
    )

    System.put_env("STORAGE_BUCKET", "backfill-temp-retention-audit")
    System.put_env("SPACES_ENDPOINT", "https://sfo3.digitaloceanspaces.com")
    System.put_env("SPACES_REGION", "sfo3")
    System.put_env("SPACES_KEY", "synthetic-storage-key")
    System.put_env("SPACES_SECRET", "synthetic-storage-secret")

    on_exit(fn ->
      Enum.each(previous_apps, fn
        {app, key, {:ok, value}} -> Application.put_env(app, key, value)
        {app, key, :error} -> Application.delete_env(app, key)
      end)

      Enum.each(previous_env, fn
        {key, nil} -> System.delete_env(key)
        {key, value} -> System.put_env(key, value)
      end)
    end)

    :ok
  end

  test "extraction and approval release S3 copies, including rejected approval, before company cleanup" do
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
    {user, _tenant, membership} = AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant})
    actor = Actor.new(user, tenant, membership)
    temp_root = :sys.get_state(TempFiles).root
    original_scratch_files = File.ls!(temp_root) |> Enum.sort()
    bytes = "%PDF-1.4\nSynthetic private invoice, no real personal data.\n"

    upload =
      Import.create_upload!(
        %{
          tenant_id: tenant.id,
          filename: "synthetic.pdf",
          content_type: "application/pdf",
          meta: %{"upload_type" => "document_extraction"}
        },
        tenant: tenant.id,
        authorize?: false
      )

    key = "uploads/#{tenant.id}/#{upload.id}-synthetic.pdf"

    upload =
      Import.mark_upload_uploaded!(
        upload,
        %{
          storage_path: key,
          byte_size: byte_size(bytes),
          sha256: Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
        },
        tenant: tenant.id,
        authorize?: false
      )

    {:ok, objects} = Agent.start_link(fn -> %{key => bytes} end)

    Req.Test.stub(:privacy_s3_stub, fn conn ->
      cond do
        conn.method == "GET" and conn.request_path == "/" ->
          prefix = URI.decode_query(conn.query_string)["prefix"]

          keys =
            Agent.get(objects, fn objects ->
              Map.keys(objects) |> Enum.filter(&String.starts_with?(&1, prefix))
            end)

          contents = Enum.map_join(keys, "", &"<Contents><Key>#{&1}</Key></Contents>")

          Plug.Conn.send_resp(
            conn,
            200,
            "<ListBucketResult><IsTruncated>false</IsTruncated>#{contents}</ListBucketResult>"
          )

        conn.method == "GET" ->
          object_key = String.trim_leading(conn.request_path, "/")
          Plug.Conn.send_resp(conn, 200, Agent.get(objects, &Map.fetch!(&1, object_key)))

        conn.method == "PUT" ->
          object_key = String.trim_leading(conn.request_path, "/")
          assert String.starts_with?(object_key, "attachments/#{tenant.id}/")
          body = Req.Test.raw_body(conn)
          Agent.update(objects, &Map.put(&1, object_key, body))
          Plug.Conn.send_resp(conn, 200, "")

        conn.method == "DELETE" ->
          object_key = String.trim_leading(conn.request_path, "/")
          Agent.update(objects, &Map.delete(&1, object_key))
          Plug.Conn.send_resp(conn, 204, "")

        true ->
          flunk("Unexpected storage stub request")
      end
    end)

    Req.Test.expect(:privacy_extractor_stub, fn conn ->
      [path] = Map.keys(:sys.get_state(TempFiles).files)
      assert File.read!(path) == bytes
      send(self(), {:extraction_copy, path})

      Req.Test.json(conn, %{
        "id" => "synthetic-extraction",
        "role" => "assistant",
        "model" => "claude-sonnet-4-6",
        "content" => [
          %{
            "type" => "tool_use",
            "id" => "synthetic-tool",
            "name" => "extract_document_data",
            "input" => %{
              "document_type" => "invoice",
              "confidence" => "high",
              "invoice_number" => "SYNTHETIC-ONLY",
              "currency" => "USD",
              "total_amount" => 25.0
            }
          }
        ],
        "stop_reason" => "tool_use",
        "usage" => %{"input_tokens" => 1, "output_tokens" => 1}
      })
    end)

    assert :ok =
             DocumentExtractionWorker.perform(%Oban.Job{
               args: %{"tenant_id" => tenant.id, "upload_id" => upload.id}
             })

    assert Import.get_upload!(upload.id, tenant: tenant.id, authorize?: false).status ==
             :committed

    assert_received {:extraction_copy, scratch_path}
    refute File.exists?(scratch_path)

    {:ok, task} =
      Inbox.get_task_for_source("upload", upload.id, tenant: tenant.id, authorize?: false)

    revenue =
      Ledger.list_canonical_accounts!(tenant: tenant.id, authorize?: false)
      |> Enum.find(&(&1.slot == "revenue"))

    payload = %{
      "document_number" => "SYNTHETIC-APPROVAL",
      "currency" => "USD",
      "total_amount" => "25.00",
      "status" => "open",
      "issued_at" => "2026-10-09T00:00:00Z",
      "lines" => [
        %{
          "line_key" => "synthetic",
          "description" => "Synthetic item",
          "amount" => "25.00",
          "account_id" => revenue.id
        }
      ]
    }

    request = %{request_id: Ecto.UUID.generate(), session_digest: String.duplicate("a", 64)}

    Agent.update(objects, &Map.put(&1, key, "altered bytes"))

    assert {:error, _} =
             DocumentApproval.approve(tenant, task.id, :invoice, payload, actor, request)

    assert Enum.sort(File.ls!(temp_root)) == original_scratch_files
    assert Inbox.get_task!(task.id, tenant: tenant.id, authorize?: false).status == :open

    Agent.update(objects, &Map.put(&1, key, bytes))
    assert {:ok, _} = DocumentApproval.approve(tenant, task.id, :invoice, payload, actor, request)
    assert Enum.sort(File.ls!(temp_root)) == original_scratch_files

    # Exercise the exact storage deletion invoked by the company cleanup worker.
    assert :ok = Storage.delete_tenant_files(tenant.id, Storage.deletion_location())
    assert Agent.get(objects, & &1) == %{}
    refute File.exists?(scratch_path)
    Agent.stop(objects)
  end
end
