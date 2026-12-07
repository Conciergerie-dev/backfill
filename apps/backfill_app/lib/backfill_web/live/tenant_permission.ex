# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Live.TenantPermission do
  @moduledoc "Checks the selected tenant and actor assigned by the authenticated LiveView session."

  def on_mount(permission, _params, _session, socket) do
    tenant = socket.assigns[:selected_tenant]

    if Backfill.Permissions.permitted_in_tenant?(
         socket.assigns[:actor],
         tenant && tenant.id,
         permission
       ) do
      {:cont, socket}
    else
      {:halt, Phoenix.LiveView.redirect(socket, to: "/")}
    end
  end
end
