# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.StoreAuthReturnTo do
  @moduledoc false

  alias BackfillWeb.AuthReturnTo

  def init(opts), do: opts

  def call(conn, _opts), do: AuthReturnTo.put_return_to_param(conn)
end
