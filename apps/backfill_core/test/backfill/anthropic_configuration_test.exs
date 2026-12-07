# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.AnthropicConfigurationTest do
  use ExUnit.Case, async: false

  alias Backfill.AnthropicClient

  setup {Req.Test, :verify_on_exit!}

  setup do
    config = Application.get_env(:backfill, AnthropicClient)
    key = System.get_env("ANTHROPIC_API_KEY")
    System.delete_env("ANTHROPIC_API_KEY")

    on_exit(fn ->
      if config,
        do: Application.put_env(:backfill, AnthropicClient, config),
        else: Application.delete_env(:backfill, AnthropicClient)

      if key,
        do: System.put_env("ANTHROPIC_API_KEY", key),
        else: System.delete_env("ANTHROPIC_API_KEY")
    end)

    :ok
  end

  test "absent and blank keys never dispatch messages or streams from either configuration source" do
    Req.Test.stub(__MODULE__, fn _conn ->
      flunk("Unconfigured provider request was dispatched")
    end)

    for source <- [:config, :environment], key <- [nil, "", " \n\t "] do
      System.delete_env("ANTHROPIC_API_KEY")
      config = [req_options: [plug: {Req.Test, __MODULE__}]]
      config = if source == :config, do: Keyword.put(config, :api_key, key), else: config
      if source == :environment and key, do: System.put_env("ANTHROPIC_API_KEY", key)
      Application.put_env(:backfill, AnthropicClient, config)

      refute AnthropicClient.configured?()
      assert {:error, :not_configured} = AnthropicClient.message("Synthetic private message")

      assert {:error, :not_configured} =
               AnthropicClient.stream("Synthetic private message", fn _ ->
                 flunk("Unexpected output")
               end)
    end
  end

  test "configured messages and streams still reach the provider" do
    Application.put_env(:backfill, AnthropicClient,
      api_key: " synthetic-key ",
      req_options: [plug: {Req.Test, __MODULE__}]
    )

    Req.Test.expect(__MODULE__, fn conn ->
      assert Plug.Conn.get_req_header(conn, "x-api-key") == ["synthetic-key"]
      Req.Test.json(conn, %{content: [%{type: "text", text: "Allowed response"}]})
    end)

    assert AnthropicClient.configured?()

    assert {:ok, %{content: [%{type: :text, text: "Allowed response"}]}} =
             AnthropicClient.message("Allowed message")

    Req.Test.expect(__MODULE__, fn conn ->
      assert Plug.Conn.get_req_header(conn, "x-api-key") == ["synthetic-key"]

      conn
      |> Plug.Conn.put_resp_content_type("text/event-stream")
      |> Plug.Conn.send_resp(
        200,
        "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"}}\n\ndata: {\"type\":\"message_stop\"}\n\n"
      )
    end)

    assert {:ok, %{stop_reason: "end_turn"}} =
             AnthropicClient.stream("Allowed stream", fn _ -> :ok end)
  end

  test "removing credentials during rate limiting prevents the next retry" do
    config = [api_key: "synthetic-key", req_options: [plug: {Req.Test, __MODULE__}]]
    Application.put_env(:backfill, AnthropicClient, config)

    Req.Test.expect(__MODULE__, fn conn ->
      Application.put_env(:backfill, AnthropicClient, Keyword.put(config, :api_key, ""))

      conn
      |> Plug.Conn.put_resp_header("retry-after", "0")
      |> Plug.Conn.send_resp(429, "rate limited")
    end)

    assert {:error, :not_configured} = AnthropicClient.message("Synthetic private retry")
  end
end
