# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Helpers.ActivityHelpersTest do
  use BackfillWeb.ConnCase, async: false

  alias Backfill.TenantsFixtures
  alias BackfillWeb.Helpers.ActivityHelpers

  setup do
    tenant = TenantsFixtures.tenant_fixture()
    Backfill.Repo.put_tenant(tenant.id)

    {:ok, tenant: tenant}
  end

  describe "load_activity_timeline/4" do
    test "uses versions already assigned on the socket", %{tenant: tenant} do
      version = version("version-from-assigns")

      socket =
        socket(tenant, %{
          versions: [version]
        })

      socket = ActivityHelpers.load_activity_timeline(socket, "invoice", Ecto.UUID.generate())

      assert [%{type: :version, data: ^version}] = socket.assigns.activity_timeline
    end

    test "explicit versions option overrides socket-assigned versions", %{tenant: tenant} do
      assigned_version = version("version-from-assigns")
      option_version = version("version-from-options")

      socket =
        socket(tenant, %{
          versions: [assigned_version]
        })

      socket =
        ActivityHelpers.load_activity_timeline(socket, "invoice", Ecto.UUID.generate(),
          versions: [option_version]
        )

      assert [%{type: :version, data: ^option_version}] = socket.assigns.activity_timeline
    end
  end

  defp socket(tenant, assigns) do
    %Phoenix.LiveView.Socket{
      assigns:
        Map.merge(
          %{
            __changed__: %{},
            tenant: tenant,
            actor: nil
          },
          assigns
        )
    }
  end

  defp version(id) do
    %{
      id: id,
      parent_version_id: nil,
      version_type: :initial,
      recorded_at: ~U[2026-04-01 12:00:00Z],
      inserted_at: ~U[2026-04-01 12:00:01Z]
    }
  end
end
