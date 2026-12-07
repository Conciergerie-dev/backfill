# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.StorageTest do
  use ExUnit.Case, async: false

  alias Backfill.Storage

  setup {Req.Test, :verify_on_exit!}

  setup do
    previous_backend = Application.get_env(:backfill_core, :storage_backend)
    previous_req_options = Application.get_env(:backfill_core, :storage_req_options)

    env_backup =
      for key <- ~w(STORAGE_BUCKET SPACES_ENDPOINT SPACES_REGION SPACES_KEY SPACES_SECRET) do
        {key, System.get_env(key)}
      end

    Req.Test.set_req_test_to_shared()

    Application.put_env(:backfill_core, :storage_backend, :s3)
    System.put_env("STORAGE_BUCKET", "backfill-test-bucket")
    System.put_env("SPACES_REGION", "sfo3")
    System.put_env("SPACES_KEY", "spaces-access-key")
    System.put_env("SPACES_SECRET", "spaces-secret-key")

    on_exit(fn ->
      if previous_backend do
        Application.put_env(:backfill_core, :storage_backend, previous_backend)
      else
        Application.delete_env(:backfill_core, :storage_backend)
      end

      if previous_req_options do
        Application.put_env(:backfill_core, :storage_req_options, previous_req_options)
      else
        Application.delete_env(:backfill_core, :storage_req_options)
      end

      Enum.each(env_backup, fn
        {key, nil} -> System.delete_env(key)
        {key, value} -> System.put_env(key, value)
      end)
    end)

    :ok
  end

  test "rejects unsupported storage backends" do
    Application.put_env(:backfill_core, :storage_backend, :unsupported)

    assert_raise RuntimeError, ~r/Unsupported storage backend :unsupported/, fn ->
      Storage.presigned_attachment_url("attachments/tenant-1/invoice.pdf", 600)
    end
  end

  test "generates a Spaces presigned download URL from a regional endpoint" do
    System.put_env("SPACES_ENDPOINT", "https://sfo3.digitaloceanspaces.com")

    {:ok, url} = Storage.presigned_attachment_url("attachments/tenant-1/invoice 1.pdf", 600)
    uri = URI.parse(url)

    assert uri.scheme == "https"
    assert uri.host == "backfill-test-bucket.sfo3.digitaloceanspaces.com"
    assert uri.path == "/attachments/tenant-1/invoice%201.pdf"

    query = URI.decode_query(uri.query)

    assert query["X-Amz-Algorithm"] == "AWS4-HMAC-SHA256"
    assert query["X-Amz-Expires"] == "600"
    assert query["X-Amz-SignedHeaders"] == "host"
    assert query["X-Amz-Credential"] =~ "spaces-access-key/"
    assert query["X-Amz-Signature"] =~ ~r/\A[0-9a-f]+\z/
  end

  test "does not duplicate the bucket when endpoint already includes it" do
    System.put_env("SPACES_ENDPOINT", "https://backfill-test-bucket.sfo3.digitaloceanspaces.com")

    {:ok, url} = Storage.presigned_export_url("exports/tenant-1/report.csv", 300)
    uri = URI.parse(url)

    assert uri.host == "backfill-test-bucket.sfo3.digitaloceanspaces.com"
    assert uri.path == "/exports/tenant-1/report.csv"
  end

  test "put_upload signs and sends a PUT request to Spaces" do
    System.put_env("SPACES_ENDPOINT", "https://sfo3.digitaloceanspaces.com")
    Application.put_env(:backfill_core, :storage_req_options, plug: {Req.Test, __MODULE__})

    Req.Test.expect(__MODULE__, fn conn when conn.method == "PUT" ->
      assert conn.host == "backfill-test-bucket.sfo3.digitaloceanspaces.com"
      assert conn.request_path == "/uploads/tenant-1/upload-1-report.csv"
      authorization = Plug.Conn.get_req_header(conn, "authorization") |> List.first()
      assert authorization =~ "AWS4-HMAC-SHA256 Credential=spaces-access-key/"
      assert authorization =~ "SignedHeaders=content-type;host;x-amz-content-sha256;x-amz-date"

      assert Plug.Conn.get_req_header(conn, "x-amz-content-sha256") |> List.first() ==
               :crypto.hash(:sha256, "hello") |> Base.encode16(case: :lower)

      assert Plug.Conn.get_req_header(conn, "x-amz-date") |> List.first() =~
               ~r/\A\d{8}T\d{6}Z\z/

      assert Plug.Conn.get_req_header(conn, "content-type") == ["application/octet-stream"]
      assert Req.Test.raw_body(conn) == "hello"

      Plug.Conn.send_resp(conn, 200, "")
    end)

    assert {:ok, "uploads/tenant-1/upload-1-report.csv"} =
             Storage.put_upload("tenant-1", "upload-1", "report.csv", "hello")
  end

  test "get_upload signs and sends a GET request to Spaces" do
    System.put_env("SPACES_ENDPOINT", "https://sfo3.digitaloceanspaces.com")
    Application.put_env(:backfill_core, :storage_req_options, plug: {Req.Test, __MODULE__})

    Req.Test.expect(__MODULE__, fn conn when conn.method == "GET" ->
      assert conn.host == "backfill-test-bucket.sfo3.digitaloceanspaces.com"
      assert conn.request_path == "/uploads/tenant-1/upload-1-report.csv"
      authorization = Plug.Conn.get_req_header(conn, "authorization") |> List.first()
      assert authorization =~ "AWS4-HMAC-SHA256 Credential=spaces-access-key/"
      assert authorization =~ "SignedHeaders=host;x-amz-content-sha256;x-amz-date"

      assert Plug.Conn.get_req_header(conn, "x-amz-content-sha256") == [
               :crypto.hash(:sha256, "") |> Base.encode16(case: :lower)
             ]

      assert Plug.Conn.get_req_header(conn, "x-amz-date") |> List.first() =~
               ~r/\A\d{8}T\d{6}Z\z/

      Plug.Conn.send_resp(conn, 200, "downloaded")
    end)

    assert {:ok, "downloaded"} = Storage.get_upload("uploads/tenant-1/upload-1-report.csv")
  end

  test "delete_attachment signs and sends a DELETE request to Spaces" do
    System.put_env("SPACES_ENDPOINT", "https://sfo3.digitaloceanspaces.com")
    Application.put_env(:backfill_core, :storage_req_options, plug: {Req.Test, __MODULE__})

    Req.Test.expect(__MODULE__, fn conn when conn.method == "DELETE" ->
      assert conn.host == "backfill-test-bucket.sfo3.digitaloceanspaces.com"
      assert conn.request_path == "/attachments/tenant-1/doc-1/invoice.pdf"
      authorization = Plug.Conn.get_req_header(conn, "authorization") |> List.first()
      assert authorization =~ "AWS4-HMAC-SHA256 Credential=spaces-access-key/"
      assert authorization =~ "SignedHeaders=host;x-amz-content-sha256;x-amz-date"

      assert Plug.Conn.get_req_header(conn, "x-amz-date") |> List.first() =~
               ~r/\A\d{8}T\d{6}Z\z/

      Plug.Conn.send_resp(conn, 204, "")
    end)

    assert :ok = Storage.delete_attachment("attachments/tenant-1/doc-1/invoice.pdf")
  end

  test "company erasure signs scoped listings and removes every page before completing" do
    System.put_env("SPACES_ENDPOINT", "https://sfo3.digitaloceanspaces.com")
    Application.put_env(:backfill_core, :storage_req_options, plug: {Req.Test, __MODULE__})
    tenant_id = Ecto.UUID.generate()
    key = "attachments/#{tenant_id}/document/private.pdf"

    Req.Test.expect(__MODULE__, fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)
      assert conn.method == "GET"
      assert conn.request_path == "/"
      assert conn.query_params == %{"list-type" => "2", "prefix" => "attachments/#{tenant_id}/"}
      assert List.first(Plug.Conn.get_req_header(conn, "authorization")) =~ "AWS4-HMAC-SHA256"
      assert_valid_listing_signature(conn)

      Plug.Conn.send_resp(
        conn,
        200,
        "<ListBucketResult><Contents><Key>#{key}</Key></Contents></ListBucketResult>"
      )
    end)

    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.method == "DELETE"
      assert conn.request_path == "/#{key}"
      Plug.Conn.send_resp(conn, 204, "")
    end)

    for prefix <- ~w(attachments uploads pdfs exports) do
      Req.Test.expect(__MODULE__, fn conn ->
        conn = Plug.Conn.fetch_query_params(conn)
        assert conn.method == "GET"
        assert conn.query_params["prefix"] == "#{prefix}/#{tenant_id}/"
        Plug.Conn.send_resp(conn, 200, "<ListBucketResult></ListBucketResult>")
      end)
    end

    assert :ok = Storage.delete_tenant_files(tenant_id, Storage.deletion_location())
  end

  test "failed or incorrectly scoped object listings cannot be mistaken for successful erasure" do
    System.put_env("SPACES_ENDPOINT", "https://sfo3.digitaloceanspaces.com")

    Application.put_env(:backfill_core, :storage_req_options,
      plug: {Req.Test, __MODULE__},
      retry: false
    )

    tenant_id = Ecto.UUID.generate()
    location = Storage.deletion_location()

    Req.Test.expect(__MODULE__, fn conn ->
      Plug.Conn.send_resp(conn, 503, "temporarily unavailable")
    end)

    assert {:error, :storage_listing_failed} = Storage.delete_tenant_files(tenant_id, location)

    Req.Test.expect(__MODULE__, fn conn ->
      Plug.Conn.send_resp(
        conn,
        200,
        "<ListBucketResult><Contents><Key>attachments/another-company/private.pdf</Key></Contents></ListBucketResult>"
      )
    end)

    assert {:error, :unexpected_storage_prefix} = Storage.delete_tenant_files(tenant_id, location)

    Req.Test.expect(__MODULE__, fn conn ->
      Plug.Conn.send_resp(
        conn,
        200,
        "<ListBucketResult><Contents><Key></Key></Contents></ListBucketResult>"
      )
    end)

    assert {:error, :storage_listing_failed} = Storage.delete_tenant_files(tenant_id, location)

    Req.Test.expect(__MODULE__, 4, fn conn ->
      Plug.Conn.send_resp(conn, 200, "<ListBucketResult></ListBucketResult>")
    end)

    assert :ok = Storage.delete_tenant_files(tenant_id, location)
  end

  defp assert_valid_listing_signature(conn) do
    [timestamp] = Plug.Conn.get_req_header(conn, "x-amz-date")
    [payload_hash] = Plug.Conn.get_req_header(conn, "x-amz-content-sha256")
    [authorization] = Plug.Conn.get_req_header(conn, "authorization")
    date = String.slice(timestamp, 0, 8)
    headers = "host:#{conn.host}\nx-amz-content-sha256:#{payload_hash}\nx-amz-date:#{timestamp}\n"

    canonical_request =
      Enum.join(
        [
          "GET",
          "/",
          conn.query_string,
          headers,
          "host;x-amz-content-sha256;x-amz-date",
          payload_hash
        ],
        "\n"
      )

    request_hash = :crypto.hash(:sha256, canonical_request) |> Base.encode16(case: :lower)
    scope = "#{date}/sfo3/s3/aws4_request"
    string_to_sign = "AWS4-HMAC-SHA256\n#{timestamp}\n#{scope}\n#{request_hash}"

    signing_key =
      Enum.reduce([date, "sfo3", "s3", "aws4_request"], "AWS4spaces-secret-key", fn value, key ->
        :crypto.mac(:hmac, :sha256, key, value)
      end)

    signature =
      :crypto.mac(:hmac, :sha256, signing_key, string_to_sign) |> Base.encode16(case: :lower)

    assert String.ends_with?(authorization, "Signature=#{signature}")
  end
end
