# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.FallbackControllerTest do
  use BackfillWeb.ConnCase, async: true

  alias BackfillWeb.Api.FallbackController

  describe "call/2" do
    test "not_found returns 404 with error message", %{conn: conn} do
      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> FallbackController.call({:error, {:not_found, "Invoice not found"}})

      assert json_response(conn, 404)["message"] == "Invoice not found"
    end

    test "server_error returns 500 with error message", %{conn: conn} do
      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> FallbackController.call({:error, {:server_error, "Something broke"}})

      body = json_response(conn, 500)
      assert body["message"] == "Something broke"
    end

    test "invalid_payload without metadata returns 422 with validation errors", %{conn: conn} do
      errors = %{amount: "must be positive", currency: "is required"}

      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> put_resp_header("x-request-id", "req_fallback")
        |> FallbackController.call({:error, {:invalid_payload, errors}})

      body = json_response(conn, 422)
      assert body["code"] == "validation_error"
      assert body["message"] == "Invalid payload"
      assert body["quarantine_id"] == nil
      assert is_list(body["errors"])
      assert body["request_id"] == "req_fallback"
    end

    test "invalid_payload with metadata returns 422 with quarantine_id", %{conn: conn} do
      errors = %{date: "invalid format"}
      meta = %{quarantine_id: "qr_123"}

      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> FallbackController.call({:error, {:invalid_payload, errors, meta}})

      body = json_response(conn, 422)
      assert body["code"] == "validation_error"
      assert body["quarantine_id"] == "qr_123"
    end

    test "unsupported_document returns 422 with message", %{conn: conn} do
      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> FallbackController.call({:error, :unsupported_document})

      body = json_response(conn, 422)
      assert body["code"] == "unsupported_document"
      assert body["message"] =~ "Unsupported document type"
    end

    test "processing_failed returns 422 with reason and quarantine_id", %{conn: conn} do
      meta = %{reason: "duplicate_document", quarantine_id: "qr_456"}

      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> FallbackController.call({:error, {:processing_failed, meta}})

      body = json_response(conn, 422)
      assert body["code"] == "processing_failed"
      assert body["reason"] == "duplicate_document"
      assert body["quarantine_id"] == "qr_456"
    end

    test "Ash.Error.Invalid returns 422 with formatted errors", %{conn: conn} do
      ash_error = %Ash.Error.Invalid{
        errors: [
          %Ash.Error.Changes.Required{field: :name, type: :attribute}
        ]
      }

      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> FallbackController.call({:error, ash_error})

      body = json_response(conn, 422)
      assert body["code"] == "validation_error"
      assert body["message"] == "Validation failed"
      assert is_list(body["errors"])
    end

    test "catch-all error returns 500 generic", %{conn: conn} do
      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> FallbackController.call({:error, :something_unexpected})

      body = json_response(conn, 500)
      assert body["message"] == "Internal server error"
    end

    test "dimension_validation_failed returns 422 with formatted dimension errors", %{conn: conn} do
      errors = %{department: ["must be valid department"], location: ["is required"]}

      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> FallbackController.call({:error, {:dimension_validation_failed, errors}})

      body = json_response(conn, 422)
      assert body["code"] == "dimension_validation_failed"
      assert body["message"] == "Dimension validation failed"
      assert is_list(body["errors"])
      assert length(body["errors"]) == 2

      fields = Enum.map(body["errors"], & &1["field"])
      assert "department" in fields
      assert "location" in fields
    end

    test "unsupported_workflow returns 422 with message", %{conn: conn} do
      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> FallbackController.call({:error, :unsupported_workflow})

      body = json_response(conn, 422)
      assert body["code"] == "unsupported_workflow"
      assert body["message"] =~ "Unsupported"
    end

    test "KeyError exception returns 500 with workflow_crashed", %{conn: conn} do
      exception = %KeyError{key: :missing_key, term: %{}}

      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> put_resp_header("x-request-id", "workflow-test")
        |> FallbackController.call({:error, exception})

      body = json_response(conn, 500)
      assert body["code"] == "workflow_crashed"
      assert body["request_id"] == "workflow-test"
      refute conn.resp_body =~ "missing_key"
    end

    test "generic exception returns 500 with workflow_crashed", %{conn: conn} do
      exception = RuntimeError.exception("something went wrong")

      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> put_resp_header("x-request-id", "workflow-test")
        |> FallbackController.call({:error, {:exception, exception}})

      body = json_response(conn, 500)
      assert body["code"] == "workflow_crashed"
      assert body["request_id"] == "workflow-test"
      refute conn.resp_body =~ "something went wrong"
    end

    test "workflow_logging_failed returns 500", %{conn: conn} do
      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> FallbackController.call({:error, {:workflow_logging_failed, :timeout}})

      body = json_response(conn, 500)
      assert body["message"] =~ "Unable to record workflow execution"
    end
  end
end
