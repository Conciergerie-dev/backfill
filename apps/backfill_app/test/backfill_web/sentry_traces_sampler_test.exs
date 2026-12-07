# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.SentryTracesSamplerTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.SentryTracesSampler

  describe "sample/1 health checks" do
    test "returns 0.0 for GET /health" do
      assert 0.0 == SentryTracesSampler.sample(%{transaction_context: %{name: "GET /health"}})
    end

    test "returns 0.0 for GET /ready" do
      assert 0.0 == SentryTracesSampler.sample(%{transaction_context: %{name: "GET /ready"}})
    end
  end

  describe "sample/1 parent sampled" do
    test "returns 1.0 when parent_sampled is true" do
      context = %{
        transaction_context: %{name: "GET /dashboard", op: "http.server"},
        parent_sampled: true
      }

      assert 1.0 == SentryTracesSampler.sample(context)
    end

    test "parent_sampled true takes precedence over http.server" do
      context = %{
        transaction_context: %{name: "GET /api/data", op: "http.server"},
        parent_sampled: true
      }

      assert 1.0 == SentryTracesSampler.sample(context)
    end
  end

  describe "sample/1 http server" do
    test "returns 0.01 for http.server operations" do
      context = %{transaction_context: %{name: "GET /api/invoices", op: "http.server"}}
      assert 0.01 == SentryTracesSampler.sample(context)
    end
  end

  describe "sample/1 oban jobs" do
    test "returns 0.05 for queue.process operations" do
      context = %{transaction_context: %{name: "SyncWorker", op: "queue.process"}}
      assert 0.05 == SentryTracesSampler.sample(context)
    end
  end

  describe "sample/1 defaults" do
    test "returns 0.01 for unknown operation types" do
      context = %{transaction_context: %{name: "some.custom.op"}}
      assert 0.01 == SentryTracesSampler.sample(context)
    end

    test "returns 0.01 for non-matching map" do
      assert 0.01 == SentryTracesSampler.sample(%{})
    end

    test "returns 0.01 for nil" do
      assert 0.01 == SentryTracesSampler.sample(nil)
    end
  end

  describe "sample/1 priority ordering" do
    test "health check takes priority over parent_sampled" do
      context = %{
        transaction_context: %{name: "GET /health"},
        parent_sampled: true
      }

      assert 0.0 == SentryTracesSampler.sample(context)
    end
  end
end
