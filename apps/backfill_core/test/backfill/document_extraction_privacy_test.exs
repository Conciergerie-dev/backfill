# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.DocumentExtractionPrivacyTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureLog

  alias Backfill.{AnthropicClient, DocumentExtractor}

  setup {Req.Test, :verify_on_exit!}

  setup do
    previous = Application.get_env(:backfill, AnthropicClient)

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
    end)

    %{path: path}
  end

  test "unexpected text is excluded from logs", %{path: path} do
    marker = "PRIVATE RESPONSE customer@example.invalid account 9876"

    Req.Test.expect(__MODULE__, fn conn ->
      Req.Test.json(conn, %{content: [%{type: "text", text: marker}]})
    end)

    log =
      capture_log(fn ->
        assert {:error, :no_tool_use_response} =
                 DocumentExtractor.extract(path, content_type: "application/pdf")
      end)

    assert log =~ "no structured tool result"
    refute log =~ marker
  end

  test "provider errors expose only safe diagnostics", %{path: path} do
    marker = "PRIVATE ERROR customer@example.invalid account 9876"

    Req.Test.expect(__MODULE__, fn conn ->
      conn
      |> Plug.Conn.put_status(400)
      |> Req.Test.json(%{
        error: %{type: "invalid_request_error", message: marker, document: marker},
        request_id: "req_synthetic123",
        private: marker
      })
    end)

    log =
      capture_log(fn ->
        assert {:error, {:api_error, 400, details}} =
                 DocumentExtractor.extract(path, content_type: "application/pdf")

        assert details == %{
                 "error" => %{"type" => "invalid_request_error"},
                 "request_id" => "req_synthetic123"
               }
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

  test "malformed response and diagnostic fields cannot be interpolated into errors", %{
    path: path
  } do
    marker = "PRIVATE MALFORMED customer@example.invalid"

    Req.Test.expect(__MODULE__, fn conn ->
      conn |> Plug.Conn.put_status(400) |> Req.Test.json(%{error: marker, request_id: marker})
    end)

    log =
      capture_log(fn ->
        assert {:error, {:api_error, 400, %{"error" => %{"type" => "provider_error"}}}} =
                 DocumentExtractor.extract(path, content_type: "application/pdf")
      end)

    refute log =~ marker

    Req.Test.expect(__MODULE__, fn conn ->
      Req.Test.json(conn, %{
        content: [%{type: "text", text: %{private: marker}}, %{unexpected: marker}]
      })
    end)

    log =
      capture_log(fn ->
        assert {:error, :no_tool_use_response} =
                 DocumentExtractor.extract(path, content_type: "application/pdf")
      end)

    refute log =~ marker
  end
end
