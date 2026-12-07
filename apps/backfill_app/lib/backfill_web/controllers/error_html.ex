# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ErrorHTML do
  @moduledoc """
  This module is invoked by your endpoint in case of errors on HTML requests.

  See config/config.exs.
  """
  use BackfillWeb, :html

  embed_templates("error_html/*")

  # Fallback for any status codes without a custom template.
  def render(template, _assigns) do
    Phoenix.Controller.status_message_from_template(template)
  end
end
