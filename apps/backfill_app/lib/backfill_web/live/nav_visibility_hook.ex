# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Live.NavVisibilityHook do
  @moduledoc """
  Navigation preferences control presentation, never access to existing records.

  Retained in the authenticated session hook chain for compatibility. Native
  authentication, resource permissions and tenant scope enforce access; a hidden
  sidebar entry must not strand an existing document or its correction workflow.
  """

  def on_mount(:check_visibility, _params, _session, socket), do: {:cont, socket}
end
