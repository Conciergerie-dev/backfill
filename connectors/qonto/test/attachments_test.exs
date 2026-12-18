# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillQonto.AttachmentsTest do
  use ExUnit.Case, async: true

  alias Backfill.Connectors.{Context, Error}
  alias BackfillQonto.Attachments

  @attachment %{
    "id" => "att-1",
    "created_at" => "2026-06-02T12:00:00.000Z",
    "file_name" => "facture-ovh.pdf",
    "file_size" => "666",
    "file_content_type" => "application/pdf",
    "url" => "https://qonto.s3.eu-west-3.amazonaws.com/att-1?X-Amz-Expires=1800",
    "probative_attachment" => %{"status" => "unavailable"}
  }

  test "lists the attachments of one transaction with their temporary URL" do
    context = context(fn _ -> response(%{"attachments" => [@attachment]}) end)

    assert {:ok, [attachment]} = Attachments.list(context, "tx-1")
    assert_received {:request, "/v2/transactions/tx-1/attachments", _params}

    assert attachment == %{
             id: "att-1",
             file_name: "facture-ovh.pdf",
             content_type: "application/pdf",
             url: "https://qonto.s3.eu-west-3.amazonaws.com/att-1?X-Amz-Expires=1800"
           }
  end

  test "an attachment without identity or URL is an invalid payload" do
    for item <- [Map.delete(@attachment, "id"), Map.put(@attachment, "url", nil)] do
      context = context(fn _ -> response(%{"attachments" => [item]}) end)
      assert {:error, %Error{kind: :invalid_payload}} = Attachments.list(context, "tx-1")
    end
  end

  test "host errors keep their retry semantics" do
    error = %Error{kind: :throttled, message: "Retry later", retry_after_ms: 2000}
    context = context(fn _ -> {:error, error} end)
    assert {:error, ^error} = Attachments.list(context, "tx-1")
  end

  test "a transaction identifier is never interpolated as a path" do
    context = context(fn _ -> response(%{"attachments" => []}) end)
    assert {:error, %Error{kind: :invalid_config}} = Attachments.list(context, "../organization")
    refute_received {:request, _, _}
  end

  defp context(responder) do
    test = self()

    %Context{
      tenant_id: "tenant",
      connection_id: "primary",
      run_id: "run",
      settings: %{},
      deadline: System.monotonic_time(:millisecond) + 60_000,
      http: fn request ->
        send(test, {:request, URI.parse(request.url).path, request.params})
        responder.(request)
      end
    }
  end

  defp response(body), do: {:ok, %{status: 200, headers: %{}, body: body}}
end
