# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Storage do
  @moduledoc """
  Storage abstraction for file uploads.

  Provides functions for storing and retrieving receipts, attachments, exports, PDFs,
  and upload blobs. Depending on runtime configuration, files are stored locally,
  or in an S3-compatible object store such as DigitalOcean Spaces.

  Single bucket per environment with key prefixes for separation:
  - `attachments/{tenant_id}/{document_id}/{filename}`
  - `exports/{tenant_id}/{timestamp}_{filename}`
  - `pdfs/{tenant_id}/{document_type}/{document_id}.pdf`
  - `uploads/{tenant_id}/{upload_id}-{filename}`
  """

  require Logger

  alias Backfill.Storage.Deletion
  alias Backfill.StoragePath

  @type storage_result :: {:ok, map()} | {:error, term()}

  @doc """
  Store an attachment file (for invoices, expenses, etc.).
  """
  @spec put_attachment(String.t(), String.t(), String.t(), binary()) :: storage_result()
  def put_attachment(tenant_id, document_id, filename, data) do
    key = attachment_key(tenant_id, document_id, filename)
    put_object(bucket(), key, data)
  end

  @doc """
  Store a record attachment with a UUID-bearing key to prevent collisions.

  Key format: `attachments/{tenant_id}/{record_type}/{record_id}/{attachment_id}/{filename}`
  """
  @spec put_record_attachment(
          String.t(),
          String.t(),
          String.t(),
          String.t(),
          String.t(),
          binary()
        ) ::
          storage_result()
  def put_record_attachment(tenant_id, record_type, record_id, attachment_id, filename, data) do
    key = record_attachment_key(tenant_id, record_type, record_id, attachment_id, filename)
    put_object(bucket(), key, data)
  end

  @doc """
  Retrieve an attachment file.
  """
  @spec get_attachment(String.t()) :: {:ok, binary()} | {:error, term()}
  def get_attachment(key) do
    case get_object(bucket(), key) do
      {:ok, %{body: body}} -> {:ok, body}
      error -> error
    end
  end

  @doc """
  Delete an attachment file.
  """
  @spec delete_attachment(String.t()) :: :ok | {:error, term()}
  def delete_attachment(key) do
    delete_object(bucket(), key)
  end

  @doc """
  Store an export file (CSV exports, reports, etc.).
  """
  @spec put_export(String.t(), String.t(), binary()) :: storage_result()
  def put_export(tenant_id, filename, data) do
    key = export_key(tenant_id, filename)
    put_object(bucket(), key, data)
  end

  @doc """
  Generate a presigned URL for downloading an export.
  """
  @spec presigned_export_url(String.t(), pos_integer()) :: {:ok, String.t()} | {:error, term()}
  def presigned_export_url(key, expires_in_seconds \\ 3600) do
    presigned_url(bucket(), key, expires_in_seconds)
  end

  @doc """
  Generate a presigned URL for an attachment.
  """
  @spec presigned_attachment_url(String.t(), pos_integer()) ::
          {:ok, String.t()} | {:error, term()}
  def presigned_attachment_url(key, expires_in_seconds \\ 3600) do
    presigned_url(bucket(), key, expires_in_seconds)
  end

  @doc """
  Store a generated PDF file (invoices, reports, etc.).
  """
  @spec put_pdf(String.t(), String.t(), String.t(), binary()) :: storage_result()
  def put_pdf(tenant_id, document_type, document_id, data) do
    key = pdf_key(tenant_id, document_type, document_id)
    put_object(bucket(), key, data)
  end

  @doc """
  Generate a presigned URL for a generated PDF.
  """
  @spec presigned_pdf_url(String.t(), pos_integer()) :: {:ok, String.t()} | {:error, term()}
  def presigned_pdf_url(key, expires_in_seconds \\ 3600) do
    presigned_url(bucket(), key, expires_in_seconds)
  end

  @doc """
  Store a CSV/spreadsheet upload blob.

  Returns `{:ok, key}` where key is the storage path for later retrieval.
  """
  @spec put_upload(String.t(), String.t(), String.t(), binary()) ::
          {:ok, String.t()} | {:error, term()}
  def put_upload(tenant_id, upload_id, filename, data) do
    key = upload_key(tenant_id, upload_id, filename)

    case put_object(bucket(), key, data) do
      {:ok, _} -> {:ok, key}
      error -> error
    end
  end

  @doc """
  Retrieve an upload blob by its storage key.

  Returns `{:ok, binary}` or `{:error, term}`.
  """
  @spec get_upload(String.t()) :: {:ok, binary()} | {:error, term()}
  def get_upload(key) do
    case get_object(bucket(), key) do
      {:ok, %{body: body}} -> {:ok, body}
      error -> error
    end
  end

  @doc "Capture non-secret storage coordinates before deleting a company."
  def deletion_location(opts \\ []) do
    location = %{"backend" => to_string(storage_backend()), "bucket" => bucket()}

    if storage_backend() == :local do
      root = Path.expand(local_root())

      location
      |> Map.put("root", root)
      |> Map.put(
        "root_identity",
        directory_identity(root, Keyword.get(opts, :expect_files?, true))
      )
    else
      config = s3_config()
      Map.merge(location, %{"host" => config.host, "region" => config.region})
    end
  end

  @doc "Erase the deleted company's storage prefixes using captured storage coordinates."
  def delete_tenant_files(tenant_id, location) do
    with {:ok, ^tenant_id} <- Ecto.UUID.cast(tenant_id),
         :ok <- verify_deletion_location(location) do
      delete_each(
        ~w(attachments uploads pdfs exports),
        &delete_tenant_prefix(tenant_id, &1, location)
      )
    else
      _ -> {:error, :invalid_tenant_id}
    end
  end

  @doc "Remove a captured tenant directory without following symlinks."
  def delete_tenant_directory(root, parts) do
    with false <- Path.expand(root) == "/",
         {:ok, path} <- StoragePath.resolve(root, parts) do
      Deletion.remove_directory(path)
    else
      true -> {:error, :unsafe_storage_root}
      error -> error
    end
  end

  @doc "Erase captured private chat uploads without touching shared company files."
  def delete_private_uploads(tenant_id, keys, location) do
    with :ok <- verify_deletion_location(location) do
      delete_each(keys, &delete_private_upload(tenant_id, &1, location))
    end
  end

  @doc """
  Capture a directory's device and inode for later storage deletion checks.

  A missing directory is only recorded as empty when no files are expected.
  Unreadable paths and non-directories are recorded as unavailable.
  """
  def directory_identity(root, expect_files? \\ false) do
    case File.lstat(root) do
      {:ok, %{type: :directory, major_device: device, inode: inode}} ->
        %{"state" => "present", "device" => device, "inode" => inode}

      {:error, :enoent} when not expect_files? ->
        %{"state" => "absent_empty"}

      _ ->
        %{"state" => "unavailable"}
    end
  end

  @doc """
  Verify that a deletion root retains its captured directory identity.

  Previously absent or unavailable roots may become available. A captured
  directory must retain its device and inode; unavailable roots are retried later.
  """
  def verify_directory_identity(root, identity) do
    current = directory_identity(root)

    cond do
      identity == current and current["state"] in ["present", "absent_empty"] -> :ok
      identity == %{"state" => "absent_empty"} and current["state"] == "present" -> :ok
      identity in [nil, %{"state" => "unavailable"}] and current["state"] == "present" -> :ok
      true -> {:error, :storage_location_changed}
    end
  end

  defp verify_deletion_location(%{"backend" => "local", "root" => root} = location),
    do: verify_directory_identity(root, location["root_identity"])

  defp verify_deletion_location(%{"backend" => "s3"}), do: :ok

  defp delete_each(items, delete) do
    Enum.reduce_while(items, :ok, fn item, :ok ->
      case delete.(item) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp delete_tenant_prefix(tenant_id, prefix, %{
         "backend" => "local",
         "root" => root,
         "bucket" => bucket
       }) do
    delete_tenant_directory(root, [bucket, prefix, tenant_id])
  end

  defp delete_tenant_prefix(tenant_id, prefix, %{
         "backend" => "s3",
         "bucket" => bucket,
         "host" => host,
         "region" => region
       }) do
    config = s3_config()

    if config.host == host and config.region == region,
      do: delete_s3_prefix(bucket, "#{prefix}/#{tenant_id}/"),
      else: {:error, :storage_location_changed}
  end

  defp delete_private_upload(tenant_id, key, location) do
    valid? =
      is_binary(key) and String.starts_with?(key, "uploads/#{tenant_id}/") and
        not String.contains?(key, ["\\", <<0>>]) and
        Enum.all?(String.split(key, "/"), &(&1 not in ["", ".", ".."]))

    if valid?, do: delete_captured_object(key, location), else: {:error, :invalid_storage_key}
  end

  defp delete_captured_object(key, %{"backend" => "local", "root" => root, "bucket" => bucket}) do
    with {:ok, path} <- StoragePath.resolve(root, [bucket, key]) do
      case File.rm(path) do
        {:error, :enoent} -> :ok
        other -> other
      end
    end
  end

  defp delete_captured_object(key, %{
         "backend" => "s3",
         "bucket" => bucket,
         "host" => host,
         "region" => region
       }) do
    config = s3_config()

    if config.host == host and config.region == region,
      do: delete_s3(bucket, key),
      else: {:error, :storage_location_changed}
  end

  defp delete_s3_prefix(bucket, prefix) do
    with {:ok, keys} <- list_s3_keys(bucket, prefix),
         :ok <- delete_each(keys, &delete_s3(bucket, &1)) do
      if keys == [], do: :ok, else: delete_s3_prefix(bucket, prefix)
    end
  end

  defp list_s3_keys(bucket, prefix) do
    with {:ok, %{status: 200, body: body}} <-
           s3_request("GET", bucket, "",
             query: [{"list-type", "2"}, {"prefix", prefix}],
             decode_body: false
           ),
         {:ok, {"ListBucketResult", _, children}} <- Saxy.SimpleForm.parse_string(body) do
      listed_s3_keys(children, prefix)
    else
      _ -> {:error, :storage_listing_failed}
    end
  end

  defp listed_s3_keys(children, prefix) do
    objects = for {"Contents", _, fields} <- children, do: fields

    keys =
      for fields <- objects,
          {"Key", _, [key]} <- fields,
          is_binary(key) and key != "",
          do: key

    truncated? = Enum.any?(children, &match?({"IsTruncated", _, ["true"]}, &1))

    cond do
      length(keys) != length(objects) or (truncated? and keys == []) ->
        {:error, :storage_listing_failed}

      not Enum.all?(keys, &String.starts_with?(&1, prefix)) ->
        {:error, :unexpected_storage_prefix}

      true ->
        {:ok, keys}
    end
  end

  # Key generation helpers

  defp attachment_key(tenant_id, document_id, filename) do
    sanitized_filename = sanitize_filename(filename)
    "attachments/#{tenant_id}/#{document_id}/#{sanitized_filename}"
  end

  defp record_attachment_key(tenant_id, record_type, record_id, attachment_id, filename) do
    sanitized_filename = sanitize_filename(filename)
    "attachments/#{tenant_id}/#{record_type}/#{record_id}/#{attachment_id}/#{sanitized_filename}"
  end

  defp export_key(tenant_id, filename) do
    timestamp = DateTime.utc_now() |> DateTime.to_unix()
    sanitized_filename = sanitize_filename(filename)
    "exports/#{tenant_id}/#{timestamp}_#{sanitized_filename}"
  end

  defp pdf_key(tenant_id, document_type, document_id) do
    "pdfs/#{tenant_id}/#{document_type}/#{document_id}.pdf"
  end

  defp upload_key(tenant_id, upload_id, filename) do
    sanitized_filename = sanitize_filename(filename)
    "uploads/#{tenant_id}/#{upload_id}-#{sanitized_filename}"
  end

  defp sanitize_filename(filename) do
    filename
    |> String.replace(~r/[^a-zA-Z0-9._-]/, "_")
    |> String.slice(0, 255)
  end

  # Low-level storage operations

  defp put_object(bucket, key, data) do
    case storage_backend() do
      :local -> put_local(bucket, key, data)
      :s3 -> put_s3(bucket, key, data)
    end
  end

  defp get_object(bucket, key) do
    case storage_backend() do
      :local -> get_local(bucket, key)
      :s3 -> get_s3(bucket, key)
    end
  end

  defp delete_object(bucket, key) do
    case storage_backend() do
      :local -> delete_local(bucket, key)
      :s3 -> delete_s3(bucket, key)
    end
  end

  defp presigned_url(bucket, key, expires_in_seconds) do
    case storage_backend() do
      :local -> {:error, :signed_download_required}
      :s3 -> presigned_url_s3(bucket, key, expires_in_seconds)
    end
  end

  # S3-compatible implementation (DigitalOcean Spaces)

  defp put_s3(bucket, key, data) do
    Logger.debug("Storing file to S3: #{bucket}/#{key}")

    case s3_request("PUT", bucket, key,
           body: data,
           headers: [{"content-type", "application/octet-stream"}]
         ) do
      {:ok, %{status: status}} when status in 200..299 -> {:ok, %{key: key, bucket: bucket}}
      {:ok, %{status: status, body: body}} -> s3_error("store file", status, body)
      {:error, reason} = error -> log_s3_request_error("store file", reason, error)
    end
  end

  defp get_s3(bucket, key) do
    Logger.debug("Retrieving file from S3: #{bucket}/#{key}")

    case s3_request("GET", bucket, key, decode_body: false) do
      {:ok, %{status: 200, body: body}} -> {:ok, %{body: body}}
      {:ok, %{status: status, body: body}} -> {:error, {status, body}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp delete_s3(bucket, key) do
    Logger.debug("Deleting file from S3: #{bucket}/#{key}")

    case s3_request("DELETE", bucket, key) do
      {:ok, %{status: status}} when status in [200, 202, 204, 404] -> :ok
      {:ok, %{status: status, body: body}} -> {:error, {status, body}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp presigned_url_s3(bucket, key, expires_in_seconds) do
    config = s3_config()
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    amz_date = Calendar.strftime(now, "%Y%m%dT%H%M%SZ")
    datestamp = Calendar.strftime(now, "%Y%m%d")
    credential_scope = "#{datestamp}/#{config.region}/s3/aws4_request"
    credential = "#{config.access_key}/#{credential_scope}"
    path = s3_object_path(key)

    query_params = [
      {"X-Amz-Algorithm", "AWS4-HMAC-SHA256"},
      {"X-Amz-Credential", credential},
      {"X-Amz-Date", amz_date},
      {"X-Amz-Expires", to_string(expires_in_seconds)},
      {"X-Amz-SignedHeaders", "host"}
    ]

    canonical_query_string =
      query_params
      |> Enum.sort()
      |> Enum.map_join("&", fn {k, v} ->
        "#{aws_uri_encode(k)}=#{aws_uri_encode(v)}"
      end)

    canonical_request =
      Enum.join(
        [
          "GET",
          path,
          canonical_query_string,
          "host:#{bucket_host(config, bucket)}\n",
          "host",
          "UNSIGNED-PAYLOAD"
        ],
        "\n"
      )

    string_to_sign =
      Enum.join(
        [
          "AWS4-HMAC-SHA256",
          amz_date,
          credential_scope,
          sha256_hex(canonical_request)
        ],
        "\n"
      )

    signature =
      datestamp
      |> signing_key(config)
      |> hmac_hex(string_to_sign)

    {:ok,
     "#{s3_base_url(config, bucket)}#{path}?#{canonical_query_string}&X-Amz-Signature=#{signature}"}
  end

  defp s3_signed_headers(config, method, bucket, path, headers, body, query) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    amz_date = Calendar.strftime(now, "%Y%m%dT%H%M%SZ")
    datestamp = Calendar.strftime(now, "%Y%m%d")
    payload_hash = payload_hash(body)
    canonical_host = bucket_host(config, bucket)

    request_headers =
      headers
      |> Enum.map(fn {name, value} -> {String.downcase(name), value} end)

    canonical_headers_list =
      [
        {"host", canonical_host},
        {"x-amz-content-sha256", payload_hash},
        {"x-amz-date", amz_date}
        | request_headers
      ]
      |> Enum.uniq_by(fn {name, _} -> name end)
      |> Enum.sort_by(fn {name, _} -> name end)

    signed_headers =
      canonical_headers_list
      |> Enum.map_join(";", fn {name, _} -> name end)

    canonical_headers =
      canonical_headers_list
      |> Enum.map_join("", fn {name, value} -> "#{name}:#{normalize_header_value(value)}\n" end)

    canonical_request =
      Enum.join(
        [
          method,
          path,
          query,
          canonical_headers,
          signed_headers,
          payload_hash
        ],
        "\n"
      )

    credential_scope = "#{datestamp}/#{config.region}/s3/aws4_request"

    string_to_sign =
      Enum.join(
        [
          "AWS4-HMAC-SHA256",
          amz_date,
          credential_scope,
          sha256_hex(canonical_request)
        ],
        "\n"
      )

    signature =
      datestamp
      |> signing_key(config)
      |> hmac_hex(string_to_sign)

    authorization =
      "AWS4-HMAC-SHA256 Credential=#{config.access_key}/#{credential_scope}, " <>
        "SignedHeaders=#{signed_headers}, Signature=#{signature}"

    canonical_headers_list
    |> Enum.reject(fn {name, _} -> name == "host" end)
    |> Kernel.++([
      {"authorization", authorization}
    ])
  end

  defp s3_base_url(config, bucket) do
    port = if config.port, do: ":#{config.port}", else: ""
    "#{config.scheme}://#{bucket_host(config, bucket)}#{port}"
  end

  defp bucket_host(config, bucket) do
    if String.starts_with?(config.host, "#{bucket}.") do
      config.host
    else
      "#{bucket}.#{config.host}"
    end
  end

  defp s3_object_path(key) do
    "/" <>
      (key
       |> String.split("/", trim: true)
       |> Enum.map_join("/", &aws_uri_encode/1))
  end

  defp s3_config do
    endpoint =
      System.get_env("SPACES_ENDPOINT") ||
        raise "SPACES_ENDPOINT env var is required for s3 storage backend"

    uri = URI.parse(endpoint)
    host = uri.host || endpoint

    %{
      scheme: uri.scheme || "https",
      host: host,
      port: uri.port,
      region:
        System.get_env("SPACES_REGION") ||
          raise("SPACES_REGION env var is required for s3 storage backend"),
      access_key:
        System.get_env("SPACES_KEY") ||
          raise("SPACES_KEY env var is required for s3 storage backend"),
      secret_key:
        System.get_env("SPACES_SECRET") ||
          raise("SPACES_SECRET env var is required for s3 storage backend")
    }
  end

  defp signing_key(datestamp, config) do
    config.secret_key
    |> then(&hmac("AWS4" <> &1, datestamp))
    |> hmac(config.region)
    |> hmac("s3")
    |> hmac("aws4_request")
  end

  defp s3_request(method, bucket, key, opts \\ []) do
    config = s3_config()
    path = s3_object_path(key)
    body = Keyword.get(opts, :body, "")
    headers = Keyword.get(opts, :headers, [])

    query =
      opts
      |> Keyword.get(:query, [])
      |> Enum.map(fn {key, value} -> {aws_uri_encode(key), aws_uri_encode(value)} end)
      |> Enum.sort()
      |> Enum.map_join("&", fn {key, value} -> "#{key}=#{value}" end)

    suffix = if query == "", do: "", else: "?#{query}"

    req_opts = [
      method: method,
      url: "#{s3_base_url(config, bucket)}#{path}#{suffix}",
      body: body,
      headers: s3_signed_headers(config, method, bucket, path, headers, body, query)
    ]

    req_opts =
      case Keyword.fetch(opts, :decode_body) do
        {:ok, decode_body} -> Keyword.put(req_opts, :decode_body, decode_body)
        :error -> req_opts
      end

    req_opts =
      case Application.get_env(:backfill_core, :storage_req_options) do
        extra_opts when is_list(extra_opts) -> Keyword.merge(req_opts, extra_opts)
        _ -> req_opts
      end

    Req.request(req_opts)
  end

  defp s3_error(action, status, body) do
    Logger.error("Failed to #{action} to S3: #{status} #{inspect(body)}")
    {:error, {status, body}}
  end

  defp log_s3_request_error(action, reason, error) do
    Logger.error("Failed to #{action} to S3: #{inspect(reason)}")
    error
  end

  defp payload_hash(body) when is_binary(body), do: sha256_hex(body)
  defp payload_hash(body), do: body |> IO.iodata_to_binary() |> sha256_hex()

  defp sha256_hex(value) when is_binary(value),
    do: :crypto.hash(:sha256, value) |> Base.encode16(case: :lower)

  defp hmac(key, value), do: :crypto.mac(:hmac, :sha256, key, value)
  defp hmac_hex(key, value), do: key |> hmac(value) |> Base.encode16(case: :lower)

  defp normalize_header_value(value) do
    value
    |> to_string()
    |> String.trim()
    |> String.replace(~r/\s+/, " ")
  end

  defp aws_uri_encode(value) do
    value
    |> to_string()
    |> :binary.bin_to_list()
    |> Enum.map(fn byte ->
      if aws_unreserved?(byte) do
        <<byte>>
      else
        "%" <> Base.encode16(<<byte>>, case: :upper)
      end
    end)
    |> IO.iodata_to_binary()
  end

  defp aws_unreserved?(char) when char in ?A..?Z, do: true
  defp aws_unreserved?(char) when char in ?a..?z, do: true
  defp aws_unreserved?(char) when char in ?0..?9, do: true
  defp aws_unreserved?(char) when char in ~c"_.-~", do: true
  defp aws_unreserved?(_char), do: false

  # Local files are private; web downloads use tenant-scoped signed routes.

  defp put_local(bucket, key, data) do
    with {:ok, path} <- local_path(bucket, key),
         :ok <- File.mkdir_p(Path.dirname(path)),
         {:ok, path} <- local_path(bucket, key),
         :ok <- File.write(path, data) do
      {:ok, %{key: key, bucket: bucket, path: path}}
    end
  end

  defp get_local(bucket, key) do
    with {:ok, path} <- local_path(bucket, key),
         {:ok, data} <- File.read(path) do
      {:ok, %{body: data}}
    end
  end

  defp delete_local(bucket, key) do
    with {:ok, path} <- local_path(bucket, key) do
      case File.rm(path) do
        :ok -> :ok
        {:error, :enoent} -> :ok
        error -> error
      end
    end
  end

  defp local_path(bucket, key) do
    Backfill.StoragePath.resolve(local_root(), [bucket, key])
  end

  defp local_root do
    Application.get_env(:backfill_core, :local_storage_path) ||
      System.get_env("LOCAL_STORAGE_PATH") || "var/storage"
  end

  # Configuration

  defp storage_backend do
    case Application.get_env(:backfill_core, :storage_backend, :local) do
      backend when backend in [:local, :s3] ->
        backend

      other ->
        raise "Unsupported storage backend #{inspect(other)}"
    end
  end

  defp bucket do
    System.get_env("STORAGE_BUCKET", "backfill-storage-dev")
  end
end
