# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.UploadPanelLiveTest do
  use ExUnit.Case, async: false

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]

  alias Phoenix.LiveView.Socket
  alias Phoenix.LiveView.UploadConfig
  alias Phoenix.LiveView.UploadEntry

  test "validate_upload shows selected documents as uploading" do
    socket = %Socket{
      assigns: %{
        __changed__: %{},
        uploads: %{document: upload_config()},
        extractions: %{},
        scan_requested: true
      }
    }

    assert {:noreply, socket} =
             BackfillWeb.UploadPanelLive.handle_event("validate_upload", %{}, socket)

    assert %{
             filename: "receipt.pdf",
             status: :uploading,
             progress: 0
           } = socket.assigns.extractions["entry-0"]

    refute socket.assigns.scan_requested

    html =
      %{
        __changed__: %{},
        uploads: %{document: upload_config()},
        panel_visible: true,
        extraction_error: nil,
        scan_requested: socket.assigns.scan_requested,
        extractions: socket.assigns.extractions
      }
      |> BackfillWeb.UploadPanelLive.render()
      |> rendered_to_string()

    row =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query_by_id("extraction-entry-0")

    assert LazyHTML.text(row) =~ "receipt.pdf"
    assert LazyHTML.text(row) =~ "Uploading..."
    refute LazyHTML.text(row) =~ "Extracting..."
  end

  test "configured scans disclose the provider and require a fresh Choose documents click" do
    previous = Application.get_env(:backfill, Backfill.AnthropicClient)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:backfill, Backfill.AnthropicClient, previous),
        else: Application.delete_env(:backfill, Backfill.AnthropicClient)
    end)

    socket = %Socket{assigns: %{__changed__: %{}}}
    Application.put_env(:backfill, Backfill.AnthropicClient, api_key: " ")

    assert {:reply, %{available: false}, denied} =
             BackfillWeb.UploadPanelLive.handle_event("request_scan", %{}, socket)

    assert denied.assigns.extraction_error =~ "not configured"
    refute denied.assigns.scan_requested
    denied_html = render_panel(denied)
    assert denied_html |> LazyHTML.query_by_id("scan-prompt") |> Enum.empty?()

    assert denied_html |> LazyHTML.query_by_id("scan-unavailable") |> LazyHTML.text() =~
             "not configured"

    Application.put_env(:backfill, Backfill.AnthropicClient, api_key: "synthetic-key")

    assert {:reply, %{available: true}, allowed} =
             BackfillWeb.UploadPanelLive.handle_event(
               "request_scan",
               %{"document_type_hint" => "invoice"},
               denied
             )

    assert allowed.assigns.extraction_error == nil
    assert allowed.assigns.document_type_hint == "invoice"
    assert allowed.assigns.scan_requested

    html = render_panel(allowed)
    prompt = LazyHTML.query_by_id(html, "scan-prompt")
    assert LazyHTML.text(prompt) =~ "entire PDFs and images"
    assert LazyHTML.text(prompt) =~ "Anthropic"
    assert LazyHTML.text(prompt) =~ "enter the documents manually"

    choose = LazyHTML.query_by_id(prompt, "choose-scan-documents")
    assert LazyHTML.text(choose) == "Choose documents"
    [command] = LazyHTML.attribute(choose, "phx-click")
    assert [["dispatch", %{"event" => "phx:choose-scan-files"}]] = Jason.decode!(command)

    assert LazyHTML.attribute(LazyHTML.query_by_id(prompt, "cancel-scan"), "phx-click") == [
             "cancel_scan"
           ]

    assert LazyHTML.attribute(
             LazyHTML.query(html, "#document-upload-form input[type=file]"),
             "id"
           ) == ["document"]
  end

  test "cancelling the prompt clears its document hint without removing existing uploads" do
    extractions = %{"existing" => %{filename: "receipt.pdf", status: :extracting}}

    socket = %Socket{
      assigns: %{
        __changed__: %{},
        scan_requested: true,
        document_type_hint: "invoice",
        extractions: extractions
      }
    }

    assert {:noreply, cancelled} =
             BackfillWeb.UploadPanelLive.handle_event("cancel_scan", %{}, socket)

    refute cancelled.assigns.scan_requested
    assert cancelled.assigns.document_type_hint == nil
    assert cancelled.assigns.extractions == extractions
    assert cancelled |> render_panel() |> LazyHTML.query_by_id("scan-prompt") |> Enum.empty?()
  end

  defp render_panel(socket) do
    %{
      __changed__: %{},
      uploads: %{document: upload_config()},
      panel_visible: true,
      extraction_error: nil,
      scan_requested: false,
      extractions: %{}
    }
    |> Map.merge(socket.assigns)
    |> BackfillWeb.UploadPanelLive.render()
    |> rendered_to_string()
    |> LazyHTML.from_fragment()
  end

  defp upload_config do
    %UploadConfig{
      name: :document,
      ref: "document",
      accept: ~w(.pdf .png .jpg .jpeg),
      auto_upload?: true,
      max_entries: 5,
      entries: [
        %UploadEntry{
          ref: "0",
          valid?: true,
          client_name: "receipt.pdf",
          client_type: "application/pdf",
          progress: 0
        }
      ],
      errors: []
    }
  end
end
