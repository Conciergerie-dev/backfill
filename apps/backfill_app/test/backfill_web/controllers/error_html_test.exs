# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ErrorHTMLTest do
  use BackfillWeb.ConnCase, async: true

  # Bring render_to_string/4 for testing custom views
  import Phoenix.Template, only: [render_to_string: 4]

  test "renders 404.html" do
    result = render_to_string(BackfillWeb.ErrorHTML, "404", "html", [])
    assert result =~ "Page not found"
    assert result =~ "Go back home"
  end

  test "renders 500.html" do
    assert render_to_string(BackfillWeb.ErrorHTML, "500", "html", []) == "Internal Server Error"
  end
end
