# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.FullscreenEditorTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias BackfillWeb.Components.FullscreenEditor

  describe "fullscreen_editor/1" do
    test "renders with required attributes" do
      html =
        render_component(&FullscreenEditor.fullscreen_editor/1,
          title: "New Invoice",
          on_close: "close",
          actions: [],
          form: [%{__slot__: :form, inner_block: fn _, _ -> "Form content" end}],
          preview: [%{__slot__: :preview, inner_block: fn _, _ -> "Preview content" end}]
        )

      assert html =~ "New Invoice"
      assert html =~ "fullscreen-editor"
      assert html =~ ~s(role="dialog")
      assert html =~ ~s(aria-modal="true")
    end

    test "renders close button with event binding" do
      html =
        render_component(&FullscreenEditor.fullscreen_editor/1,
          title: "Test Editor",
          on_close: "close_editor",
          actions: [],
          form: [%{__slot__: :form, inner_block: fn _, _ -> "Form" end}],
          preview: [%{__slot__: :preview, inner_block: fn _, _ -> "Preview" end}]
        )

      assert html =~ ~s(phx-click="close_editor")
      assert html =~ ~s(phx-key="Escape")
      assert html =~ ~s(phx-window-keydown="close_editor")
    end

    test "renders with fixed positioning at correct z-index" do
      html =
        render_component(&FullscreenEditor.fullscreen_editor/1,
          title: "Test",
          on_close: "close",
          actions: [],
          form: [%{__slot__: :form, inner_block: fn _, _ -> "" end}],
          preview: [%{__slot__: :preview, inner_block: fn _, _ -> "" end}]
        )

      assert html =~ "fixed"
      assert html =~ "inset-0"
      assert html =~ "z-[60]"
    end

    test "renders with custom id" do
      html =
        render_component(&FullscreenEditor.fullscreen_editor/1,
          id: "custom-editor-id",
          title: "Custom Editor",
          on_close: "close",
          actions: [],
          form: [%{__slot__: :form, inner_block: fn _, _ -> "" end}],
          preview: [%{__slot__: :preview, inner_block: fn _, _ -> "" end}]
        )

      assert html =~ ~s(id="custom-editor-id")
      assert html =~ ~s(aria-labelledby="custom-editor-id-title")
    end

    test "renders split pane layout" do
      html =
        render_component(&FullscreenEditor.fullscreen_editor/1,
          title: "Split Pane Test",
          on_close: "close",
          actions: [],
          form: [%{__slot__: :form, inner_block: fn _, _ -> "" end}],
          preview: [%{__slot__: :preview, inner_block: fn _, _ -> "" end}]
        )

      assert html =~ ~s(phx-hook="ResizablePanes")
      assert html =~ ~s(data-pane="form")
      assert html =~ ~s(data-resize-handle)
      assert html =~ ~s(role="separator")
      assert html =~ "flex-1"
    end
  end
end
