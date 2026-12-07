# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.RegistryTest do
  @moduledoc """
  Tests for policy registry priority ordering and conflict resolution.
  """
  use Backfill.DataCase, async: true

  import Backfill.TenantsFixtures, only: [tenant_fixture: 0]

  alias Backfill.Policies.AccountingPolicy
  alias Backfill.Policies.Registry
  alias Backfill.Repo

  describe "list_applicable_to_document/2" do
    test "returns built-in policies for invoice documents without tenant policies" do
      document = %{document_type: "invoice", tenant_id: Ecto.UUID.generate()}

      policies = Registry.list_applicable_to_document(document)

      assert length(policies) == 1
      assert hd(policies).module == Backfill.Policies.InvoicePack
      assert hd(policies).priority == 100
      assert hd(policies).exclusive == false
    end

    test "returns empty list for unknown document types" do
      document = %{document_type: "unknown", tenant_id: Ecto.UUID.generate()}

      policies = Registry.list_applicable_to_document(document)

      assert policies == []
    end

    test "routes internal FX revaluation versions to the exclusive built-in pack" do
      document = %{document_type: "fx_revaluation", tenant_id: Ecto.UUID.generate()}

      assert [policy] = Registry.list_applicable_to_document(document)
      assert policy.module == Backfill.Policies.FxRevaluationPack
      assert policy.exclusive
    end

    test "returns tenant policies ordered by priority when available" do
      tenant = tenant_fixture()

      # Create policies with different priorities
      {:ok, _p1} =
        create_policy(tenant.id, %{name: "Low Priority", priority: 200, status: "active"})

      {:ok, _p2} =
        create_policy(tenant.id, %{name: "High Priority", priority: 50, status: "active"})

      {:ok, _p3} =
        create_policy(tenant.id, %{name: "Medium Priority", priority: 100, status: "active"})

      document = %{document_type: "invoice", tenant_id: tenant.id}

      policies = Registry.list_applicable_to_document(document)

      assert length(policies) == 3
      priorities = Enum.map(policies, & &1.priority)
      assert priorities == [50, 100, 200]
    end

    test "excludes non-active policies" do
      tenant = tenant_fixture()

      {:ok, _active} =
        create_policy(tenant.id, %{name: "Active", priority: 100, status: "active"})

      {:ok, _draft} = create_policy(tenant.id, %{name: "Draft", priority: 50, status: "draft"})

      {:ok, _archived} =
        create_policy(tenant.id, %{name: "Archived", priority: 75, status: "archived"})

      document = %{document_type: "invoice", tenant_id: tenant.id}

      policies = Registry.list_applicable_to_document(document)

      assert length(policies) == 1
      assert hd(policies).name == "Active"
    end
  end

  describe "resolve_conflicts/2" do
    test "returns all policies when none are exclusive" do
      policies = [
        %{id: "1", priority: 50, exclusive: false, name: "A"},
        %{id: "2", priority: 100, exclusive: false, name: "B"},
        %{id: "3", priority: 150, exclusive: false, name: "C"}
      ]

      document = %{id: "doc1", document_type: "invoice", tenant_id: "tenant1"}

      result = Registry.resolve_conflicts(policies, document)

      assert length(result) == 3
    end

    test "stops at exclusive policy and skips remaining" do
      policies = [
        %{id: "1", priority: 50, exclusive: false, name: "A"},
        %{id: "2", priority: 100, exclusive: true, name: "B (exclusive)"},
        %{id: "3", priority: 150, exclusive: false, name: "C (skipped)"}
      ]

      document = %{id: "doc1", document_type: "invoice", tenant_id: "tenant1"}

      result = Registry.resolve_conflicts(policies, document)

      assert length(result) == 2
      assert Enum.map(result, & &1.id) == ["1", "2"]
    end

    test "first policy as exclusive returns only that policy" do
      policies = [
        %{id: "1", priority: 50, exclusive: true, name: "A (exclusive)"},
        %{id: "2", priority: 100, exclusive: false, name: "B (skipped)"},
        %{id: "3", priority: 150, exclusive: false, name: "C (skipped)"}
      ]

      document = %{id: "doc1", document_type: "invoice", tenant_id: "tenant1"}

      result = Registry.resolve_conflicts(policies, document)

      assert length(result) == 1
      assert hd(result).id == "1"
    end

    test "handles empty policy list" do
      document = %{id: "doc1", document_type: "invoice", tenant_id: "tenant1"}

      result = Registry.resolve_conflicts([], document)

      assert result == []
    end
  end

  describe "get_policy/1" do
    test "returns InvoicePack for known policy ID" do
      policy_id = Registry.invoice_to_journal_policy_id()

      assert {:ok, Backfill.Policies.InvoicePack} = Registry.get_policy(policy_id)
    end

    test "returns error for unknown policy ID" do
      assert {:error, :policy_not_found} = Registry.get_policy("unknown-uuid")
    end

    test "returns error for non-string input" do
      assert {:error, :policy_not_found} = Registry.get_policy(nil)
      assert {:error, :policy_not_found} = Registry.get_policy(123)
    end
  end

  # Helper functions

  defp create_policy(tenant_id, attrs) do
    # Use template policies with a known template_key so they resolve to
    # a working module (InvoicePack). This is necessary because the Registry
    # filters out policies without executable modules.
    defaults = %{
      tenant_id: tenant_id,
      name: "Test Policy #{System.unique_integer([:positive])}",
      policy_type: "template",
      is_template: true,
      template_key: "invoice_to_journal",
      category: "saas",
      status: "draft",
      priority: 100,
      exclusive: false
    }

    %AccountingPolicy{}
    |> AccountingPolicy.changeset(Map.merge(defaults, attrs))
    |> Repo.insert()
  end
end
