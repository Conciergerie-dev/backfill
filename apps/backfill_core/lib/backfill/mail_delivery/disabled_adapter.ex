# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.MailDelivery.DisabledAdapter do
  @moduledoc "Explicit no-mail mode; never reports undelivered email as sent."
  use Swoosh.Adapter, required_config: []

  @impl true
  def deliver(_email, _config), do: {:error, :mail_not_configured}
end
