# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.ResourceMissingRlsTest do
  use ExUnit.Case, async: true

  alias Backfill.Harness.Rules.ResourceMissingRls

  describe "check/2" do
    test "passes for a fully configured resource" do
      contents = """
      defmodule GoodResource do
        use Ash.Resource,
          data_layer: AshPostgres.DataLayer,
          authorizers: [Ash.Policy.Authorizer]

        use Backfill.ResourcePolicy
        use Backfill.ResourceRls
      end
      """

      findings =
        ResourceMissingRls.check("apps/backfill_core/lib/backfill/resources/good.ex", contents)

      assert findings == []
    end

    test "flags missing Ash.Policy.Authorizer" do
      contents = """
      defmodule BadResource do
        use Ash.Resource,
          data_layer: AshPostgres.DataLayer

        use Backfill.ResourcePolicy
        use Backfill.ResourceRls
      end
      """

      findings =
        ResourceMissingRls.check("apps/backfill_core/lib/backfill/resources/bad.ex", contents)

      assert Enum.any?(findings, &String.contains?(&1.message, "Authorizer"))
    end

    test "flags missing ResourcePolicy" do
      contents = """
      defmodule BadResource do
        use Ash.Resource,
          data_layer: AshPostgres.DataLayer,
          authorizers: [Ash.Policy.Authorizer]

        use Backfill.ResourceRls
      end
      """

      findings =
        ResourceMissingRls.check("apps/backfill_core/lib/backfill/resources/bad.ex", contents)

      assert Enum.any?(findings, &String.contains?(&1.message, "ResourcePolicy"))
    end

    test "allows Attachment to use explicit policies without ResourcePolicy" do
      contents = """
      defmodule Backfill.Resources.Attachment do
        use Ash.Resource,
          data_layer: AshPostgres.DataLayer,
          authorizers: [Ash.Policy.Authorizer]

        use Backfill.ResourceRls

        policies do
          policy always() do
            authorize_if(always())
          end
        end
      end
      """

      findings =
        ResourceMissingRls.check(
          "apps/backfill_core/lib/backfill/resources/attachment.ex",
          contents
        )

      refute Enum.any?(findings, &String.contains?(&1.message, "ResourcePolicy"))
    end

    test "still flags arbitrary custom policy resources without ResourcePolicy" do
      contents = """
      defmodule Backfill.Resources.CustomPolicyResource do
        use Ash.Resource,
          data_layer: AshPostgres.DataLayer,
          authorizers: [Ash.Policy.Authorizer]

        use Backfill.ResourceRls

        policies do
          policy always() do
            authorize_if(always())
          end
        end
      end
      """

      findings =
        ResourceMissingRls.check(
          "apps/backfill_core/lib/backfill/resources/custom_policy_resource.ex",
          contents
        )

      assert Enum.any?(findings, &String.contains?(&1.message, "ResourcePolicy"))
    end

    test "flags missing ResourceRls" do
      contents = """
      defmodule BadResource do
        use Ash.Resource,
          data_layer: AshPostgres.DataLayer,
          authorizers: [Ash.Policy.Authorizer]

        use Backfill.ResourcePolicy
      end
      """

      findings =
        ResourceMissingRls.check("apps/backfill_core/lib/backfill/resources/bad.ex", contents)

      assert Enum.any?(findings, &String.contains?(&1.message, "ResourceRls"))
    end

    test "skips non-Postgres resources" do
      contents = """
      defmodule EmbeddedResource do
        use Ash.Resource
      end
      """

      findings =
        ResourceMissingRls.check(
          "apps/backfill_core/lib/backfill/resources/embedded.ex",
          contents
        )

      assert findings == []
    end

    test "flags non-multitenancy Postgres resource when ResourceRls removed" do
      contents = """
      defmodule WorkflowExecution do
        use Ash.Resource,
          data_layer: AshPostgres.DataLayer,
          authorizers: [Ash.Policy.Authorizer]

        use Backfill.ResourcePolicy
      end
      """

      findings =
        ResourceMissingRls.check(
          "apps/backfill_core/lib/backfill/resources/workflow_execution.ex",
          contents
        )

      assert Enum.any?(findings, &String.contains?(&1.message, "ResourceRls"))
    end

    test "returns all three sub-check findings when all are missing" do
      contents = """
      defmodule TotallyBadResource do
        use Ash.Resource,
          data_layer: AshPostgres.DataLayer
      end
      """

      findings =
        ResourceMissingRls.check("apps/backfill_core/lib/backfill/resources/bad.ex", contents)

      assert length(findings) == 3
      messages = Enum.map(findings, & &1.message)
      assert Enum.any?(messages, &String.contains?(&1, "Authorizer"))
      assert Enum.any?(messages, &String.contains?(&1, "ResourcePolicy"))
      assert Enum.any?(messages, &String.contains?(&1, "ResourceRls"))
    end

    test "comment mentioning Authorizer does not satisfy check" do
      contents = """
      defmodule BadResource do
        use Ash.Resource,
          data_layer: AshPostgres.DataLayer
        # TODO: add Ash.Policy.Authorizer
        # TODO: add use Backfill.ResourcePolicy
        # TODO: add use Backfill.ResourceRls
      end
      """

      findings =
        ResourceMissingRls.check("apps/backfill_core/lib/backfill/resources/bad.ex", contents)

      assert length(findings) == 3
    end

    test "moduledoc mentioning macros does not satisfy check" do
      contents = """
      defmodule BadResource do
        @moduledoc \"\"\"
        This resource requires:
        - authorizers: [Ash.Policy.Authorizer]
        - use Backfill.ResourcePolicy
        - use Backfill.ResourceRls
        \"\"\"

        use Ash.Resource,
          data_layer: AshPostgres.DataLayer
      end
      """

      findings =
        ResourceMissingRls.check("apps/backfill_core/lib/backfill/resources/bad.ex", contents)

      assert length(findings) == 3
    end
  end
end
