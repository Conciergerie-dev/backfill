# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.PageController do
  use BackfillWeb, :controller

  def redirect_to_default(conn, _params) do
    redirect(conn, to: ~p"/dashboard")
  end
end
