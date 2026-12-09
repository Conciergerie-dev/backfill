# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.MistralClientTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Backfill.MistralClient

  setup {Req.Test, :verify_on_exit!}

  setup do
    previous = Application.get_env(:backfill, MistralClient)

    Application.put_env(:backfill, MistralClient,
      api_key: "synthetic-key",
      req_options: [plug: {Req.Test, __MODULE__}]
    )

    on_exit(fn ->
      if previous,
        do: Application.put_env(:backfill, MistralClient, previous),
        else: Application.delete_env(:backfill, MistralClient)
    end)

    :ok
  end

  defp ocr_response(conn, body \\ %{"pages" => [], "document_annotation" => nil}) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(200, Jason.encode!(body))
  end

  defp read_json(conn) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    {Jason.decode!(body), conn}
  end

  test "sends a base64 PDF as document_url to the EU /v1/ocr endpoint" do
    pdf = "%PDF-1.4 synthetic"

    Req.Test.expect(__MODULE__, fn conn ->
      {request, conn} = read_json(conn)

      assert conn.method == "POST"
      assert conn.host == "api.eu.mistral.ai"
      assert conn.request_path == "/v1/ocr"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer synthetic-key"]
      assert request["model"] == "mistral-ocr-latest"

      assert request["document"] == %{
               "type" => "document_url",
               "document_url" => "data:application/pdf;base64," <> Base.encode64(pdf)
             }

      ocr_response(conn)
    end)

    assert {:ok, %{"pages" => []}} =
             MistralClient.ocr(%{content_type: "application/pdf", data: pdf})
  end

  test "sends an image as image_url" do
    png = <<137, 80, 78, 71>>

    Req.Test.expect(__MODULE__, fn conn ->
      {request, conn} = read_json(conn)

      assert request["document"] == %{
               "type" => "image_url",
               "image_url" => "data:image/png;base64," <> Base.encode64(png)
             }

      ocr_response(conn)
    end)

    assert {:ok, _} = MistralClient.ocr(%{content_type: "image/png", data: png})
  end

  test "merges extra body fields such as the annotation format" do
    Req.Test.expect(__MODULE__, fn conn ->
      {request, conn} = read_json(conn)
      assert request["document_annotation_prompt"] == "Extract."
      ocr_response(conn)
    end)

    assert {:ok, _} =
             MistralClient.ocr(%{content_type: "application/pdf", data: "x"},
               body: %{document_annotation_prompt: "Extract."}
             )
  end

  test "returns :not_configured without api key" do
    Application.put_env(:backfill, MistralClient, api_key: "  ")

    assert {:error, :not_configured} =
             MistralClient.ocr(%{content_type: "application/pdf", data: "x"})

    refute MistralClient.configured?()
  end

  test "maps a 4xx or 5xx to api_error without echoing the body" do
    Req.Test.expect(__MODULE__, fn conn ->
      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(422, Jason.encode!(%{"message" => "secret invoice text"}))
    end)

    assert {:error, {:api_error, 422, details}} =
             MistralClient.ocr(%{content_type: "application/pdf", data: "x"})

    refute inspect(details) =~ "secret invoice text"
  end

  for {status, type} <- [
        {401, "authentication_error"},
        {403, "permission_error"},
        {404, "not_found_error"},
        {413, "request_too_large"},
        {400, "invalid_request_error"},
        {503, "api_error"}
      ] do
    test "maps HTTP #{status} to the #{type} category" do
      Req.Test.expect(__MODULE__, &Plug.Conn.send_resp(&1, unquote(status), ""))

      assert {:error, {:api_error, unquote(status), %{"error" => %{"type" => unquote(type)}}}} =
               MistralClient.ocr(%{content_type: "application/pdf", data: "x"})
    end
  end

  test "a timeout is not retried: the OCR may still be running and billed" do
    Req.Test.expect(__MODULE__, 1, &Req.Test.transport_error(&1, :timeout))

    assert {:error, {:network_error, :provider_unavailable}} =
             MistralClient.ocr(%{content_type: "application/pdf", data: "x"})
  end

  test "maps a 429 after the retries to rate_limited" do
    Req.Test.expect(__MODULE__, 4, fn conn ->
      conn
      |> Plug.Conn.put_resp_header("retry-after", "0")
      |> Plug.Conn.send_resp(429, "")
    end)

    capture_log(fn ->
      assert {:error, {:rate_limited, _}} =
               MistralClient.ocr(%{content_type: "application/pdf", data: "x"})
    end)
  end

  test "a non-json success body is invalid_response" do
    Req.Test.expect(__MODULE__, fn conn -> Plug.Conn.send_resp(conn, 200, "oops") end)

    assert {:error, :invalid_response} =
             MistralClient.ocr(%{content_type: "application/pdf", data: "x"})
  end

  test "never logs the api key or the document" do
    Req.Test.expect(__MODULE__, fn conn -> Plug.Conn.send_resp(conn, 500, "boom") end)

    log =
      capture_log(fn ->
        MistralClient.ocr(%{content_type: "application/pdf", data: "confidential-pdf"})
      end)

    refute log =~ "synthetic-key"
    refute log =~ "confidential-pdf"
  end
end
