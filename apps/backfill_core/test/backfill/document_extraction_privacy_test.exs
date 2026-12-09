# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.DocumentExtractionPrivacyTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureLog

  alias Backfill.{AnthropicClient, DocumentExtractor, MistralClient}

  setup {Req.Test, :verify_on_exit!}

  setup do
    previous = Application.get_env(:backfill, AnthropicClient)
    previous_mistral = Application.get_env(:backfill, MistralClient)

    Application.put_env(:backfill, MistralClient,
      api_key: "synthetic-key",
      req_options: [plug: {Req.Test, __MODULE__}]
    )

    Application.put_env(:backfill, AnthropicClient,
      api_key: "synthetic-key",
      req_options: [plug: {Req.Test, __MODULE__}]
    )

    path =
      Path.join(
        System.tmp_dir!(),
        "backfill-private-extraction-#{System.unique_integer([:positive])}.pdf"
      )

    File.write!(path, "%PDF-1.4\nSynthetic private financial document\n")

    on_exit(fn ->
      File.rm(path)

      if previous,
        do: Application.put_env(:backfill, AnthropicClient, previous),
        else: Application.delete_env(:backfill, AnthropicClient)

      if previous_mistral,
        do: Application.put_env(:backfill, MistralClient, previous_mistral),
        else: Application.delete_env(:backfill, MistralClient)
    end)

    %{path: path}
  end

  test "unexpected OCR text is excluded from logs", %{path: path} do
    marker = "PRIVATE RESPONSE customer@example.invalid account 9876"

    Req.Test.expect(__MODULE__, fn conn ->
      Req.Test.json(conn, %{pages: [%{index: 0, markdown: marker}], document_annotation: nil})
    end)

    log =
      capture_log(fn ->
        assert {:error, :invalid_response} =
                 DocumentExtractor.extract(path, content_type: "application/pdf")
      end)

    assert log =~ "no structured annotation"
    refute log =~ marker
  end

  test "provider errors expose only safe diagnostics", %{path: path} do
    marker = "PRIVATE ERROR customer@example.invalid account 9876"

    Req.Test.expect(__MODULE__, fn conn ->
      conn
      |> Plug.Conn.put_status(400)
      |> Req.Test.json(%{message: marker, detail: [%{msg: marker}], private: marker})
    end)

    log =
      capture_log(fn ->
        assert {:error, {:api_error, 400, details}} =
                 DocumentExtractor.extract(path, content_type: "application/pdf")

        assert details == %{"error" => %{"type" => "invalid_request_error"}}
      end)

    refute log =~ marker
  end

  test "malformed retry headers do not raise or expose provider data" do
    marker = "PRIVATE-RETRY-customer@example.invalid"
    config = Application.get_env(:backfill, AnthropicClient)

    Req.Test.expect(__MODULE__, fn conn ->
      Application.put_env(:backfill, AnthropicClient, Keyword.put(config, :api_key, ""))
      conn |> Plug.Conn.put_resp_header("retry-after", marker) |> Plug.Conn.send_resp(429, marker)
    end)

    log =
      capture_log(fn ->
        assert {:error, :not_configured} = AnthropicClient.message("Synthetic private message")
      end)

    refute log =~ marker
  end

  test "a malformed annotation cannot be interpolated into errors or logs", %{path: path} do
    marker = "PRIVATE MALFORMED customer@example.invalid"

    Req.Test.expect(__MODULE__, fn conn ->
      Req.Test.json(conn, %{
        pages: [],
        document_annotation: Jason.encode!(%{"document_type" => marker, "vendor_name" => marker})
      })
    end)

    log =
      capture_log(fn ->
        assert {:error, :invalid_response} =
                 DocumentExtractor.extract(path, content_type: "application/pdf")
      end)

    refute log =~ marker
  end
end
