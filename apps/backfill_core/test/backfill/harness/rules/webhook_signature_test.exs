# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.WebhookSignatureTest do
  use ExUnit.Case, async: true

  alias Backfill.Harness.Rules.WebhookSignature

  describe "check/2" do
    test "passes for a well-structured webhook controller" do
      contents = """
      defmodule WebhookController do
        def handle(conn, _params) do
          raw_body = conn.assigns[:raw_body]
          sig = get_req_header(conn, "stripe-signature")

          case verify_signature(raw_body, sig) do
            {:ok, _} ->
              event = Jason.decode!(raw_body)
              process(event)
            {:error, _} ->
              send_resp(conn, 401, "bad sig")
          end
        end
      end
      """

      findings =
        WebhookSignature.check(
          "apps/backfill_app/lib/backfill_web/controllers/webhook_controller.ex",
          contents
        )

      assert findings == []
    end

    test "flags missing raw_body read" do
      contents = """
      defmodule WebhookController do
        def handle(conn, params) do
          event = Jason.decode!(conn.body)
          verify_signature(event)
        end
      end
      """

      findings =
        WebhookSignature.check(
          "apps/backfill_app/lib/backfill_web/controllers/webhook_controller.ex",
          contents
        )

      assert Enum.any?(findings, &String.contains?(&1.message, "raw_body"))
    end

    test "flags missing verification function" do
      contents = """
      defmodule WebhookController do
        def handle(conn, _params) do
          raw_body = conn.assigns[:raw_body]
          event = Jason.decode!(raw_body)
          process(event)
        end
      end
      """

      findings =
        WebhookSignature.check(
          "apps/backfill_app/lib/backfill_web/controllers/webhook_controller.ex",
          contents
        )

      assert Enum.any?(findings, &String.contains?(&1.message, "verification"))
    end

    test "flags Jason.decode before verify" do
      contents = """
      defmodule WebhookController do
        def handle(conn, _params) do
          raw_body = conn.assigns[:raw_body]
          event = Jason.decode!(raw_body)
          verify_signature(raw_body, sig)
          process(event)
        end
      end
      """

      findings =
        WebhookSignature.check(
          "apps/backfill_app/lib/backfill_web/controllers/webhook_controller.ex",
          contents
        )

      assert Enum.any?(findings, &String.contains?(&1.message, "before"))
    end

    test "comment mentioning verify does not satisfy check" do
      contents = """
      defmodule WebhookController do
        # TODO: verify signature before processing
        def handle(conn, _params) do
          raw_body = conn.assigns[:raw_body]
          event = Jason.decode!(raw_body)
          process(event)
        end
      end
      """

      findings =
        WebhookSignature.check(
          "apps/backfill_app/lib/backfill_web/controllers/webhook_controller.ex",
          contents
        )

      assert Enum.any?(findings, &String.contains?(&1.message, "verification"))
    end

    test "comment mentioning raw_body does not satisfy check" do
      contents = """
      defmodule WebhookController do
        # We should read conn.assigns[:raw_body] here
        def handle(conn, _params) do
          verify_webhook(conn.body_params)
        end
      end
      """

      findings =
        WebhookSignature.check(
          "apps/backfill_app/lib/backfill_web/controllers/webhook_controller.ex",
          contents
        )

      assert Enum.any?(findings, &String.contains?(&1.message, "raw_body"))
    end

    test "defp verify definition does not count as verification call" do
      contents = """
      defmodule WebhookController do
        def handle(conn, _params) do
          raw_body = conn.assigns[:raw_body]
          event = Jason.decode!(raw_body)
          process(event)
        end

        defp verify_signature(body, sig) do
          :crypto.mac(:hmac, :sha256, secret(), body) == sig
        end
      end
      """

      findings =
        WebhookSignature.check(
          "apps/backfill_app/lib/backfill_web/controllers/webhook_controller.ex",
          contents
        )

      assert Enum.any?(findings, &String.contains?(&1.message, "verification"))
    end

    test "moduledoc mentioning verify does not satisfy check" do
      contents = """
      defmodule WebhookController do
        @moduledoc \"\"\"
        This controller should verify webhook signatures.
        Uses conn.assigns[:raw_body] for verification.
        \"\"\"

        def handle(conn, _params) do
          process(conn.body_params)
        end
      end
      """

      findings =
        WebhookSignature.check(
          "apps/backfill_app/lib/backfill_web/controllers/webhook_controller.ex",
          contents
        )

      assert Enum.any?(findings, &String.contains?(&1.message, "raw_body"))
      assert Enum.any?(findings, &String.contains?(&1.message, "verification"))
    end
  end
end
