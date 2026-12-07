# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.IncidentRewind.AffectedScopeFenceTest do
  use ExUnit.Case, async: true

  alias Backfill.LedgerCI.IncidentRewind.AffectedScopeFence

  @digest String.duplicate("a", 64)
  @other_digest String.duplicate("b", 64)

  test "canonical binding is order-independent and rejects duplicate or cross-tenant members" do
    attrs = fence_attrs()
    assert {:ok, fence} = AffectedScopeFence.new(attrs)

    reordered = %{
      attrs
      | documents: Enum.reverse(attrs.documents),
        dependencies: Enum.reverse(attrs.dependencies)
    }

    assert {:ok, reordered_fence} = AffectedScopeFence.new(reordered)
    assert reordered_fence.binding_digest == fence.binding_digest
    assert reordered_fence.documents == fence.documents
    assert reordered_fence.dependencies == fence.dependencies

    [document | _rest] = attrs.documents

    assert {:error, :duplicate_scope_member} =
             AffectedScopeFence.new(%{attrs | documents: [document, document]})

    assert {:error, :invalid_document_member} =
             AffectedScopeFence.new(%{
               attrs
               | documents: [Map.put(document, :tenant_id, Ecto.UUID.generate())]
             })

    assert {:error, :invalid_document_member} =
             AffectedScopeFence.new(%{
               attrs
               | documents: [Map.put(document, :document_type, "finance.invoice")]
             })
  end

  test "activation drains permits and revalidates exact heads and dependency epochs" do
    permit_id = Ecto.UUID.generate()
    attrs = %{fence_attrs() | preexisting_permit_ids: [permit_id]}
    assert {:ok, fence} = AffectedScopeFence.new(attrs)

    assert {:error, :permits_not_drained} =
             AffectedScopeFence.activate(fence, fence.token, current_scope(attrs))

    assert {:ok, drained} = AffectedScopeFence.drain_permit(fence, permit_id, fence.token)

    stale_scope =
      attrs
      |> current_scope()
      |> update_in([:documents, Access.at(0), :head_content_hash], fn _digest -> @other_digest end)

    assert {:error, :document_head_stale} =
             AffectedScopeFence.activate(drained, drained.token, stale_scope)

    dependency_stale =
      attrs
      |> current_scope()
      |> update_in([:dependencies, Access.at(0), :epoch], &(&1 + 1))

    assert {:error, :dependency_stale} =
             AffectedScopeFence.activate(drained, drained.token, dependency_stale)

    assert {:ok, active} =
             AffectedScopeFence.activate(drained, drained.token, current_scope(attrs))

    assert active.state == :active
  end

  test "affected documents require the exact active repair permit while unrelated work continues" do
    attrs = fence_attrs()
    assert {:ok, draining} = AffectedScopeFence.new(attrs)

    assert {:ok, active} =
             AffectedScopeFence.activate(draining, draining.token, current_scope(attrs))

    [affected, unrelated] = attrs.documents

    normal_write = %{
      tenant_id: attrs.tenant_id,
      document_id: affected.document_id,
      kind: :normal
    }

    assert {:error, :affected_document_fenced} =
             AffectedScopeFence.authorize_document_write(active, normal_write)

    repair =
      normal_write
      |> Map.put(:kind, :incident_repair)
      |> Map.put(:incident_id, active.incident_id)
      |> Map.put(:owner_id, active.owner_id)
      |> Map.put(:fencing_token, active.token)
      |> Map.put(:binding_digest, active.binding_digest)

    assert :ok = AffectedScopeFence.authorize_document_write(active, repair)

    assert {:error, :affected_document_fenced} =
             AffectedScopeFence.authorize_document_write(
               active,
               Map.put(repair, :fencing_token, active.token - 1)
             )

    assert :ok =
             AffectedScopeFence.authorize_document_write(active, %{
               tenant_id: attrs.tenant_id,
               document_id: Ecto.UUID.generate(),
               kind: :normal
             })

    assert :ok =
             AffectedScopeFence.authorize_document_write(active, %{
               tenant_id: Ecto.UUID.generate(),
               document_id: affected.document_id,
               kind: :normal
             })

    assert {:error, :repair_document_not_declared} =
             AffectedScopeFence.authorize_document_write(
               active,
               %{repair | document_id: Ecto.UUID.generate()}
             )

    assert unrelated.document_id != affected.document_id
  end

  test "global dependencies are fenced and stale owners lose compare-and-swap authority" do
    attrs = fence_attrs()
    assert {:ok, draining} = AffectedScopeFence.new(attrs)

    assert {:ok, active} =
             AffectedScopeFence.activate(draining, draining.token, current_scope(attrs))

    [dependency | _rest] = attrs.dependencies

    request = %{
      tenant_id: attrs.tenant_id,
      dependency_kind: dependency.kind,
      dependency_id: dependency.dependency_id,
      kind: :normal
    }

    assert {:error, :global_dependency_fenced} =
             AffectedScopeFence.authorize_dependency_write(active, request)

    assert {:ok, replaced} =
             AffectedScopeFence.replace_owner(active, active.token, Ecto.UUID.generate())

    assert replaced.token == active.token + 1

    assert {:error, :stale_fencing_token} =
             AffectedScopeFence.replace_owner(replaced, active.token, Ecto.UUID.generate())

    repair =
      request
      |> Map.put(:kind, :incident_repair)
      |> Map.put(:incident_id, replaced.incident_id)
      |> Map.put(:owner_id, replaced.owner_id)
      |> Map.put(:fencing_token, replaced.token)
      |> Map.put(:binding_digest, replaced.binding_digest)

    assert :ok = AffectedScopeFence.authorize_dependency_write(replaced, repair)

    assert {:ok, retained} =
             AffectedScopeFence.retain(replaced, replaced.token, "landed mismatch")

    assert retained.state == :retained

    assert {:error, :global_dependency_fenced} =
             AffectedScopeFence.authorize_dependency_write(retained, repair)
  end

  test "JSON-round-tripped requests are parsed and malformed requests fail closed" do
    attrs = fence_attrs()
    assert {:ok, draining} = AffectedScopeFence.new(attrs)

    assert {:ok, active} =
             AffectedScopeFence.activate(draining, draining.token, current_scope(attrs))

    [document | _rest] = attrs.documents
    [dependency | _rest] = attrs.dependencies

    assert {:error, :affected_document_fenced} =
             AffectedScopeFence.authorize_document_write(active, %{
               "tenant_id" => attrs.tenant_id,
               "document_id" => document.document_id,
               "kind" => "normal"
             })

    assert :ok =
             AffectedScopeFence.authorize_document_write(active, %{
               "tenant_id" => attrs.tenant_id,
               "document_id" => document.document_id,
               "kind" => "incident_repair",
               "incident_id" => active.incident_id,
               "owner_id" => active.owner_id,
               "fencing_token" => active.token,
               "binding_digest" => active.binding_digest
             })

    assert {:error, :global_dependency_fenced} =
             AffectedScopeFence.authorize_dependency_write(active, %{
               "tenant_id" => attrs.tenant_id,
               "dependency_kind" => dependency.kind,
               "dependency_id" => dependency.dependency_id,
               "kind" => "normal"
             })

    assert :ok =
             AffectedScopeFence.authorize_dependency_write(active, %{
               "tenant_id" => attrs.tenant_id,
               "dependency_kind" => dependency.kind,
               "dependency_id" => dependency.dependency_id,
               "kind" => "incident_repair",
               "incident_id" => active.incident_id,
               "owner_id" => active.owner_id,
               "fencing_token" => active.token,
               "binding_digest" => active.binding_digest
             })

    assert {:error, :invalid_write_request} =
             AffectedScopeFence.authorize_document_write(active, %{
               "tenant_id" => attrs.tenant_id,
               "kind" => "normal"
             })

    assert {:error, :invalid_write_request} =
             AffectedScopeFence.authorize_document_write(active, %{
               "tenant_id" => "not-a-uuid",
               "document_id" => document.document_id
             })

    assert {:error, :invalid_write_request} =
             AffectedScopeFence.authorize_dependency_write(active, %{
               "tenant_id" => attrs.tenant_id,
               "dependency_kind" => dependency.kind,
               "kind" => "normal"
             })

    assert {:error, :invalid_write_request} =
             AffectedScopeFence.authorize_dependency_write(active, %{
               "tenant_id" => attrs.tenant_id,
               "dependency_kind" => "unsupported",
               "dependency_id" => dependency.dependency_id
             })
  end

  defp fence_attrs do
    tenant_id = Ecto.UUID.generate()

    %{
      tenant_id: tenant_id,
      incident_id: Ecto.UUID.generate(),
      owner_id: Ecto.UUID.generate(),
      scope_digest: @digest,
      authority_digest: @other_digest,
      token: 7,
      documents: [
        document(tenant_id, @digest),
        document(tenant_id, @other_digest)
      ],
      dependencies: [
        dependency(tenant_id, "configuration", "account-config", 4, @digest),
        dependency(tenant_id, "period_lock", "2026-07", 9, @other_digest)
      ],
      preexisting_permit_ids: []
    }
  end

  defp document(tenant_id, digest) do
    %{
      tenant_id: tenant_id,
      document_type: "finance.expense",
      document_id: Ecto.UUID.generate(),
      head_version_id: Ecto.UUID.generate(),
      head_content_hash: digest
    }
  end

  defp dependency(tenant_id, kind, id, epoch, digest) do
    %{
      tenant_id: tenant_id,
      kind: kind,
      dependency_id: id,
      epoch: epoch,
      digest: digest
    }
  end

  defp current_scope(attrs) do
    %{documents: attrs.documents, dependencies: attrs.dependencies}
  end
end
