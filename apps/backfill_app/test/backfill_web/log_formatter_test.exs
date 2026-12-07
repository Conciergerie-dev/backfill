# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.LogFormatterTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.LogFormatter

  # LogFormatter.new/1 returns {module, config} per Erlang :logger convention.
  # The :logger handler calls format/2 with just the config map.
  defp make_config do
    {_module, config} = LogFormatter.new([])
    config
  end

  describe "format/2" do
    test "strips :conn from metadata and does not crash on nil remote_ip" do
      fake_conn = %{remote_ip: nil, method: "GET", request_path: "/test"}

      event = %{
        level: :info,
        msg: {:string, "test message"},
        meta: %{
          time: System.system_time(:microsecond),
          conn: fake_conn,
          domain: [:elixir]
        }
      }

      result = LogFormatter.format(event, make_config())

      # Should produce output without crashing (the bug was crashing on nil remote_ip)
      assert is_binary(result) or is_list(result)
    end

    test "passes through events without :conn in metadata" do
      event = %{
        level: :info,
        msg: {:string, "plain message"},
        meta: %{
          time: System.system_time(:microsecond),
          domain: [:elixir]
        }
      }

      result = LogFormatter.format(event, make_config())
      assert is_binary(result) or is_list(result)
    end

    test "removes conn but preserves message content" do
      event = %{
        level: :info,
        msg: {:string, "order-processed-xyz"},
        meta: %{
          time: System.system_time(:microsecond),
          domain: [:elixir],
          conn: %{remote_ip: nil}
        }
      }

      result = LogFormatter.format(event, make_config())
      output = IO.iodata_to_binary(result)
      assert output =~ "order-processed-xyz"
      refute output =~ "remote_ip"
    end
  end

  describe "new/1" do
    test "returns {module, config} tuple" do
      {module, config} = LogFormatter.new([])
      assert module == LogFormatter
      assert is_map(config)
    end
  end
end
