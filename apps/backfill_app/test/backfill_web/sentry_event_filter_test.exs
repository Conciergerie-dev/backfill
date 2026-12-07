# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.SentryEventFilterTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.SentryEventFilter
  alias Sentry.Interfaces.{Breadcrumb, Request, Span}

  test "SDK password-reset request context omits credentials, personal data and proxy headers" do
    secret = "SYNTHETIC_PRIVATE_VALUE"

    conn =
      Plug.Test.conn(:post, "/reset-password/#{secret}?token=#{secret}", %{
        "user" => %{"password" => secret, "password_confirmation" => secret},
        "customers" => [%{"email" => secret, "address" => secret}],
        "code" => secret
      })
      |> Plug.Conn.put_req_header("x-forwarded-for", secret)
      |> Plug.Conn.put_req_header("forwarded", secret)
      |> Plug.Conn.put_req_header("x-real-ip", secret)
      |> Plug.Conn.put_req_header("user-agent", secret)
      |> Plug.Conn.put_req_header("referer", secret)
      |> Plug.Conn.put_req_header("authorization", secret)
      |> Plug.Conn.put_req_header("x-backfill-browser-api-token", secret)
      |> Plug.Conn.put_req_header("x-custom-private-header", secret)
      |> Plug.Conn.put_req_header("content-type", "application/x-www-form-urlencoded")

    request = Sentry.PlugContext.build_request_interface_data(conn, [])
    event = Sentry.Event.create_event(request: request, message: "Request failed")
    filtered = SentryEventFilter.before_send(event)

    assert %Request{} = filtered.request
    assert filtered.request.url == "/reset-password/:token"
    assert filtered.request.method == "POST"
    assert filtered.request.data == nil
    assert filtered.request.cookies == nil
    assert filtered.request.query_string == nil
    assert filtered.request.headers == %{"content-type" => "application/x-www-form-urlencoded"}
    refute Map.has_key?(filtered.request.env, "REMOTE_ADDR")
    refute Map.has_key?(filtered.request.env, "REMOTE_PORT")
    refute inspect(filtered.request) =~ secret
  end

  test "request context keeps safe diagnostic fields and omits every body representation" do
    for data <- [%{password_confirmation: "PRIVATE"}, [%{"token" => "PRIVATE"}], "PRIVATE"] do
      event = %{
        request: %{
          url: "https://user:PRIVATE@example.com/v1/invoices/invoice-id?secret=PRIVATE#PRIVATE",
          method: "GET",
          data: data,
          cookies: %{"session" => "PRIVATE"},
          query_string: %{"secret" => "PRIVATE"},
          headers: %{"accept" => "application/json", "cookie" => "PRIVATE"},
          env: %{"SERVER_NAME" => "localhost", "SERVER_PORT" => 4000, "REQUEST_ID" => "req-123"},
          other_payload: "PRIVATE"
        }
      }

      filtered = SentryEventFilter.before_send(event)
      assert filtered.request.url == "/v1/invoices/:id"
      assert filtered.request.headers == %{"accept" => "application/json"}
      assert filtered.request.env == event.request.env
      refute inspect(filtered) =~ "PRIVATE"
    end
  end

  test "all capability routes are normalized and unmatched or malformed URLs fail closed" do
    for {method, url, expected} <- [
          {"GET", "/reset-password/PRIVATE", "/reset-password/:token"},
          {"POST", "/pay/PRIVATE/checkout", "/pay/:token/checkout"},
          {"GET", "/pay/PRIVATE/success", "/pay/:token/success"},
          {"GET", "/downloads/uploads?token=PRIVATE", "/downloads/uploads"},
          {"GET", "/downloads/attachments?token=PRIVATE", "/downloads/attachments"},
          {"GET", "/downloads/pdf_exports/PRIVATE?token=PRIVATE",
           "/downloads/pdf_exports/:export_id"},
          {"GET", "/downloads/csv_exports/PRIVATE?token=PRIVATE",
           "/downloads/csv_exports/:export_id"},
          {"GET", "/email/unsubscribe?token=PRIVATE", "/email/unsubscribe"},
          {"GET", "/companies/switch/PRIVATE?token=PRIVATE", "/companies/switch/:tenant_id"},
          {"GET", "/unknown/PRIVATE", "/[UNMATCHED]"},
          {"GET", "http://[PRIVATE", "/[UNMATCHED]"},
          {"GET", "http://[PRIVATE/reset-password/PRIVATE", "/[UNMATCHED]"},
          {"GET", "?token=PRIVATE", "/[UNMATCHED]"},
          {"GET", "https://example.com/", "/"},
          {"GET", nil, "/[UNMATCHED]"}
        ] do
      result = SentryEventFilter.before_send(%{request: %{url: url, method: method}})
      assert result.request.url == expected
      refute inspect(result.request) =~ "PRIVATE"
    end
  end

  test "SDK transaction root and every child span omit raw URLs, identifiers and SQL payloads" do
    data = %{
      "url.path" => "/reset-password/PRIVATE",
      "http.route" => "/reset-password/PRIVATE",
      "url.query" => "token=PRIVATE",
      "url.full" => "https://example.com/reset-password/PRIVATE?token=PRIVATE",
      "http.url" => "https://example.com/PRIVATE",
      "client.address" => "PRIVATE",
      "network.peer.address" => "PRIVATE",
      "user_agent.original" => "PRIVATE",
      "http.request.header.authorization" => "PRIVATE",
      "http.request.method" => "POST",
      "http.response.status_code" => 500,
      "network.protocol.version" => "1.1",
      "custom.payload" => %{"password_confirmation" => "PRIVATE"}
    }

    span = %Span{
      trace_id: "trace-123",
      span_id: "span-123",
      parent_span_id: "parent-123",
      start_timestamp: 1,
      timestamp: 2,
      op: "http.server",
      status: "internal_error",
      description: "POST /reset-password/PRIVATE from PRIVATE",
      data: data,
      tags: %{"private" => "PRIVATE"}
    }

    database_span = %{
      span
      | op: "db",
        description: "SELECT 'PRIVATE'",
        data: %{
          "db.system" => "postgresql",
          "db.statement" => "SELECT 'PRIVATE'",
          "db.operation" => "SELECT"
        }
    }

    transaction =
      Sentry.Transaction.new(%{
        span_id: "parent-123",
        start_timestamp: 1,
        timestamp: 3,
        transaction: "POST /reset-password/PRIVATE",
        contexts: %{trace: Map.from_struct(span)},
        data: %{"PRIVATE" => "PRIVATE"},
        tags: %{"private" => "PRIVATE"},
        spans: [span, database_span]
      })

    filtered = SentryEventFilter.before_send(transaction)
    assert %Sentry.Transaction{} = filtered
    assert filtered.transaction == "POST /reset-password/:token"
    assert filtered.contexts.trace.description == filtered.transaction
    assert filtered.contexts.trace.data["url.path"] == "/reset-password/:token"
    assert filtered.contexts.trace.data["http.route"] == "/reset-password/:token"
    assert filtered.contexts.trace.data["http.response.status_code"] == 500
    assert filtered.contexts.trace.trace_id == "trace-123"
    assert filtered.start_timestamp == 1
    assert filtered.timestamp == 3

    [http, database] = filtered.spans
    assert %Span{} = http
    assert http.description == filtered.transaction
    assert http.status == "internal_error"
    assert http.parent_span_id == "parent-123"
    assert database.description == "db"
    assert database.data == %{"db.system" => "postgresql", "db.operation" => "SELECT"}
    refute inspect(filtered) =~ "PRIVATE"
  end

  test "queue trace diagnostics survive while arbitrary operation names and tags are omitted" do
    event = %{
      contexts: %{
        trace: %{
          op: "queue.process",
          description: "PRIVATE",
          data: %{
            "messaging.system" => "oban",
            "oban.job.worker" => "Backfill.Workers.EmailWorker",
            "oban.job.queue" => "emails",
            "oban.job.attempt" => 2,
            "oban.job.args" => "PRIVATE"
          }
        }
      },
      spans: [
        %{op: "PRIVATE", description: "PRIVATE", data: nil, tags: %{"private" => "PRIVATE"}}
      ]
    }

    filtered = SentryEventFilter.before_send(event)
    assert filtered.contexts.trace.description == "Backfill.Workers.EmailWorker"
    assert filtered.contexts.trace.data["oban.job.attempt"] == 2
    assert hd(filtered.spans).description == "operation"
    refute inspect(filtered) =~ "PRIVATE"
  end

  test "user and breadcrumb context retains only intended safe fields" do
    event = %{
      user: %{id: "user-123", email: "PRIVATE", ip_address: "PRIVATE"},
      breadcrumbs: [
        %{
          message: "HTTP request",
          data: %{
            "status_code" => 500,
            "peer_ip" => "PRIVATE",
            :user_agent => "PRIVATE",
            "url" => "PRIVATE",
            "password_confirmation" => "PRIVATE"
          }
        },
        %{message: "SQL query", data: %{"query" => "PRIVATE"}},
        %{message: "Operation started"}
      ]
    }

    filtered = SentryEventFilter.before_send(event)
    assert filtered.user == %{id: "user-123"}
    assert hd(filtered.breadcrumbs).data == %{"status_code" => 500}

    assert Enum.map(filtered.breadcrumbs, & &1.message) == [
             "HTTP request",
             "SQL query",
             "Operation started"
           ]

    refute inspect(filtered) =~ "PRIVATE"
  end

  test "LiveView SDK breadcrumb text and extra context cannot restore removed private values" do
    event = %{
      extra: %{
        :user_agent => "PRIVATE",
        "user_agent" => "PRIVATE",
        :socket_id => "socket-123",
        :tenant_id => "tenant-123",
        :reason => "validation_error"
      },
      breadcrumbs: [
        %Breadcrumb{
          category: "web.live_view.params",
          message: "https://example.com/invoices/PRIVATE?search=PRIVATE",
          data: %{params: %{"search" => "PRIVATE"}, uri: "/invoices/PRIVATE"},
          timestamp: 1
        },
        %Breadcrumb{
          category: "web.live_view.info",
          message: "{:record_changed, %{email: \"PRIVATE\"}}",
          timestamp: 2
        },
        %Breadcrumb{
          category: "web.live_view.mount",
          message: "Mounted live view",
          data: %{"token" => "PRIVATE"},
          timestamp: 3
        }
      ]
    }

    filtered = SentryEventFilter.before_send(event)

    assert filtered.extra == %{
             socket_id: "socket-123",
             tenant_id: "tenant-123",
             reason: "validation_error"
           }

    [params, info, mount] = filtered.breadcrumbs
    assert %Breadcrumb{} = params
    assert params.message == "/invoices/:id"
    assert params.category == "web.live_view.params"
    assert params.timestamp == 1
    assert info.message == "LiveView message received"
    assert info.category == "web.live_view.info"
    assert info.timestamp == 2
    assert mount.message == "Mounted live view"
    refute inspect(filtered) =~ "PRIVATE"
  end

  test "missing context is safe and exception diagnostics remain available" do
    exception = [
      %{
        type: "RuntimeError",
        value: "Operation failed",
        stacktrace: %{frames: [%{module: "Example", function: "run", lineno: 42}]}
      }
    ]

    event = %{message: "Operation failed", exception: exception}

    assert SentryEventFilter.before_send(event) == event

    assert SentryEventFilter.before_send(%{
             request: nil,
             user: nil,
             breadcrumbs: nil,
             contexts: nil
           }) ==
             %{request: nil, user: nil, breadcrumbs: nil, contexts: nil}

    assert SentryEventFilter.before_send(%{user: %{"id" => "user-123", "email" => "PRIVATE"}}).user ==
             %{"id" => "user-123"}
  end
end
