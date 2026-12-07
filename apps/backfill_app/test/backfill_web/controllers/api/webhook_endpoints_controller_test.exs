# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.WebhookEndpointsControllerTest do
  use BackfillWeb.ConnCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Backfill.ApiClientsFixtures

  alias Backfill.Domains.Platform

  describe "GET /v1/webhook_endpoints" do
    test "returns 401 without valid auth", %{conn: conn} do
      conn = get(conn, "/v1/webhook_endpoints")
      assert json_response(conn, 401)
    end

    test "requires connectors read scope", %{conn: conn} do
      client = api_client_fixture(%{scopes: ["finance:read"]})

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/webhook_endpoints")

      assert %{
               "status" => "error",
               "code" => "forbidden",
               "message" => "This endpoint requires the 'connectors:read' scope"
             } = json_response(conn, 403)
    end

    test "lists endpoints without secret material", %{conn: conn} do
      client = api_client_fixture(%{scopes: ["connectors:read", "connectors:write"]})
      endpoint = create_endpoint!(client)

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/webhook_endpoints")

      assert %{
               "object" => "list",
               "data" => [%{"id" => id, "object" => "webhook_endpoint", "data" => data}],
               "pagination" => %{"total_count" => 1}
             } = json_response(conn, 200)

      assert id == endpoint["id"]
      assert data["url"] == "https://example.com/webhooks"
      assert data["event_types"] == ["journal_entry.posted"]
      assert data["secret_prefix"] =~ "whsec_"
      refute Map.has_key?(data, "secret")
    end
  end

  describe "POST /v1/webhook_endpoints" do
    test "requires connectors write scope", %{conn: conn} do
      client = api_client_fixture(%{scopes: ["connectors:read"]})

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/webhook_endpoints", %{})

      assert %{
               "status" => "error",
               "code" => "forbidden",
               "message" => "This endpoint requires the 'connectors:write' scope"
             } = json_response(conn, 403)
    end

    test "creates a webhook endpoint and returns the secret once", %{conn: conn} do
      client = api_client_fixture(%{scopes: ["connectors:write"]})

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/webhook_endpoints", %{
          "url" => "https://example.com/webhooks",
          "description" => "Accounting events",
          "event_types" => ["canonical_version.created", "journal_entry.posted"]
        })

      response = json_response(conn, 201)

      assert %{
               "object" => "webhook_endpoint",
               "data" => %{
                 "url" => "https://example.com/webhooks",
                 "description" => "Accounting events",
                 "event_types" => ["canonical_version.created", "journal_entry.posted"],
                 "secret" => secret,
                 "secret_prefix" => secret_prefix
               }
             } = response

      assert String.starts_with?(secret, "whsec_")
      assert String.starts_with?(secret_prefix, "whsec_")

      assert_audit_log(
        client.tenant_id,
        "webhook_endpoint.created",
        response["id"],
        client.id,
        %{
          "url" => "https://example.com/webhooks",
          "event_types" => ["canonical_version.created", "journal_entry.posted"],
          "secret_prefix" => secret_prefix
        }
      )
    end

    test "rejects non-HTTPS URLs and unknown events", %{conn: conn} do
      client = api_client_fixture(%{scopes: ["connectors:write"]})

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/webhook_endpoints", %{
          "url" => "http://example.com/webhooks",
          "event_types" => ["missing.event"]
        })

      assert %{
               "status" => "error",
               "code" => "validation_error",
               "details" => %{"url" => _, "event_types" => _}
             } = json_response(conn, 422)
    end
  end

  describe "DELETE /v1/webhook_endpoints/:id" do
    test "requires connectors write scope", %{conn: conn} do
      client = api_client_fixture(%{scopes: ["connectors:read"]})

      conn =
        conn
        |> bearer_auth(client)
        |> delete("/v1/webhook_endpoints/#{Ecto.UUID.generate()}")

      assert %{
               "status" => "error",
               "code" => "forbidden",
               "message" => "This endpoint requires the 'connectors:write' scope"
             } = json_response(conn, 403)
    end

    test "deletes an endpoint", %{conn: conn} do
      client = api_client_fixture(%{scopes: ["connectors:read", "connectors:write"]})
      endpoint = create_endpoint!(client)

      delete_conn =
        conn
        |> bearer_auth(client)
        |> delete("/v1/webhook_endpoints/#{endpoint["id"]}")

      assert %{"id" => id, "object" => "webhook_endpoint", "deleted" => true} =
               json_response(delete_conn, 200)

      assert id == endpoint["id"]

      assert_audit_log(
        client.tenant_id,
        "webhook_endpoint.deleted",
        endpoint["id"],
        client.id,
        %{"url" => "https://example.com/webhooks"}
      )

      list_conn =
        build_conn()
        |> bearer_auth(client)
        |> get("/v1/webhook_endpoints")

      assert %{"data" => []} = json_response(list_conn, 200)
    end

    test "returns 404 for another tenant's endpoint", %{conn: conn} do
      owner = api_client_fixture(%{scopes: ["connectors:write"]})
      other = api_client_fixture(%{scopes: ["connectors:write"]})
      endpoint = create_endpoint!(owner)

      conn =
        conn
        |> bearer_auth(other)
        |> delete("/v1/webhook_endpoints/#{endpoint["id"]}")

      assert %{"status" => "error", "code" => "not_found"} = json_response(conn, 404)
    end
  end

  defp assert_audit_log(tenant_id, action, resource_id, actor_id, expected_metadata) do
    %{success: n} = Oban.drain_queue(queue: :audit)
    assert n >= 1

    {:ok, logs} =
      Platform.list_audit_logs(
        %{action_filter: action, resource_type_filter: nil, actor_id_filter: nil},
        tenant: tenant_id,
        authorize?: false
      )

    log = Enum.find(logs, &(&1.resource_id == resource_id))
    assert log
    assert log.actor_type == "api_client"
    assert log.actor_id == actor_id
    assert log.resource_type == "webhook_endpoint"

    for {key, value} <- expected_metadata do
      assert log.metadata[key] == value
    end

    refute Map.has_key?(log.metadata, "secret")
  end

  defp create_endpoint!(client) do
    conn =
      build_conn()
      |> bearer_auth(client)
      |> post("/v1/webhook_endpoints", %{
        "url" => "https://example.com/webhooks",
        "event_types" => ["journal_entry.posted"]
      })

    json_response(conn, 201)
  end

  defp bearer_auth(conn, client) do
    conn
    |> put_req_header("authorization", "Bearer #{client.token}")
    |> put_req_header("content-type", "application/json")
  end
end
