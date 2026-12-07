# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.ApiControllerHelperDriftTest do
  use ExUnit.Case, async: true

  alias Backfill.Harness.Rules.ApiControllerHelperDrift

  describe "check/2" do
    test "flags local projection cleanup despite shared helpers" do
      contents = """
      defmodule BackfillWeb.Api.ItemsController do
        def index(conn, params) do
          json(conn, H.serialize_projected_list([], "item", &project_item/1, %{}))
        end

        defp project_item(item), do: item
        defp compact_nil_values(map), do: map
      end
      """

      findings =
        ApiControllerHelperDrift.check(
          "apps/backfill_app/lib/backfill_web/controllers/api/items_controller.ex",
          contents
        )

      assert Enum.any?(
               findings,
               &String.contains?(&1.message, "local projection/serialization cleanup")
             )
    end

    test "flags mixed request, query, and response helper concerns" do
      contents = """
      defmodule BackfillWeb.Api.ItemsController do
        def index(conn, params) do
          query
        end

        defp maybe_put_type(attrs, type), do: attrs
        defp maybe_filter_type(query, type), do: query
        defp build_export_query(params), do: params
        defp project_item(item), do: item
      end
      """

      findings =
        ApiControllerHelperDrift.check(
          "apps/backfill_app/lib/backfill_web/controllers/api/items_controller.ex",
          contents
        )

      assert Enum.any?(findings, &String.contains?(&1.message, "mixes request normalization"))
    end

    test "flags controller-adjacent support modules too" do
      contents = """
      defmodule BackfillWeb.Api.ItemsControllerSupport do
        def normalize_update_params(params), do: params
        def build_index_query(params), do: params
        def project_item(item), do: item
      end
      """

      findings =
        ApiControllerHelperDrift.check(
          "apps/backfill_app/lib/backfill_web/controllers/api/items_controller_support.ex",
          contents
        )

      assert Enum.any?(findings, &String.contains?(&1.message, "mixes request normalization"))
    end

    test "ignores non-api controller files" do
      contents = """
      defmodule BackfillWeb.ItemsController do
        defp maybe_put_type(attrs, type), do: attrs
        defp maybe_filter_type(query, type), do: query
        defp project_item(item), do: item
      end
      """

      findings =
        ApiControllerHelperDrift.check(
          "apps/backfill_app/lib/backfill_web/controllers/items_controller.ex",
          contents
        )

      assert findings == []
    end

    test "passes focused API controllers" do
      contents = """
      defmodule BackfillWeb.Api.HealthController do
        def show(conn, params) do
          json(conn, H.serialize_projected_record(%{}, "health", project_health(%{})))
        end

        defp project_health(payload), do: payload
      end
      """

      findings =
        ApiControllerHelperDrift.check(
          "apps/backfill_app/lib/backfill_web/controllers/api/health_controller.ex",
          contents
        )

      assert findings == []
    end
  end
end
