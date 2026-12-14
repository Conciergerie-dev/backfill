# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.DocumentExtractorTest do
  use ExUnit.Case, async: false

  alias Backfill.DocumentExtractor
  alias Backfill.MistralClient

  setup {Req.Test, :verify_on_exit!}

  setup do
    previous = Application.get_env(:backfill, MistralClient)

    Application.put_env(:backfill, MistralClient,
      api_key: "synthetic-key",
      req_options: [plug: {Req.Test, __MODULE__}]
    )

    on_exit(fn ->
      if previous,
        do: Application.put_env(:backfill, MistralClient, previous),
        else: Application.delete_env(:backfill, MistralClient)
    end)

    path = Path.join(System.tmp_dir!(), "extractor-#{System.unique_integer([:positive])}.pdf")
    File.write!(path, "%PDF-1.4 synthetic")
    on_exit(fn -> File.rm(path) end)

    %{path: path}
  end

  defp respond(conn, annotation) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(
      200,
      Jason.encode!(%{
        "pages" => [%{"index" => 0, "markdown" => "x"}],
        "document_annotation" => annotation
      })
    )
  end

  test "asks mistral for a json_schema annotation built from the extraction schema", %{path: path} do
    Req.Test.expect(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      request = Jason.decode!(body)
      format = request["document_annotation_format"]

      assert format["type"] == "json_schema"
      assert format["json_schema"]["name"] == "extract_document_data"
      schema = format["json_schema"]["schema"]
      assert "invoice" in schema["properties"]["document_type"]["enum"]
      assert schema["properties"]["confidence"]["enum"] == ["high", "medium", "low", nil]
      assert request["document_annotation_prompt"] =~ "financial document extraction"

      respond(conn, Jason.encode!(%{"document_type" => "unknown"}))
    end)

    assert {:ok, _} = DocumentExtractor.extract(path, content_type: "application/pdf")
  end

  # Left optional, the fields are simply not answered: a real invoice came back with 3 of them.
  test "every field is requested, null when absent, down to the nested rows", %{path: path} do
    Req.Test.expect(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      schema = Jason.decode!(body)["document_annotation_format"]["json_schema"]["schema"]
      rows = schema["properties"]["tax_breakdown"]

      for object <- [schema, rows["items"], schema["properties"]["transactions"]["items"]] do
        assert Enum.sort(object["required"]) == Enum.sort(Map.keys(object["properties"]))
        assert object["additionalProperties"] == false
      end

      assert schema["properties"]["document_type"]["type"] == "string"
      assert schema["properties"]["total_amount"]["type"] == ["number", "null"]
      assert rows["type"] == ["array", "null"]
      assert rows["items"]["properties"]["rate"]["type"] == ["number", "null"]

      respond(
        conn,
        Jason.encode!(%{
          "document_type" => "invoice",
          "total_amount" => 123.3,
          "due_date" => nil,
          "vat_mention" => nil,
          "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 102.75, "tax_amount" => nil}]
        })
      )
    end)

    assert DocumentExtractor.extract(path, content_type: "application/pdf") ==
             {:ok,
              %{
                "document_type" => "invoice",
                "total_amount" => 123.3,
                "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 102.75}]
              }}
  end

  test "the document type hint reaches the annotation prompt", %{path: path} do
    Req.Test.expect(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      assert Jason.decode!(body)["document_annotation_prompt"] =~
               "expects this document to be a receipt"

      respond(conn, Jason.encode!(%{"document_type" => "receipt"}))
    end)

    assert {:ok, %{"document_type" => "receipt"}} =
             DocumentExtractor.extract(path,
               content_type: "application/pdf",
               document_type_hint: "receipt"
             )
  end

  test "returns the decoded annotation validated against the schema", %{path: path} do
    annotation = %{
      "document_type" => "invoice",
      "confidence" => "high",
      "vendor_name" => "OVH",
      "total_amount" => 12.0
    }

    Req.Test.expect(__MODULE__, &respond(&1, Jason.encode!(annotation)))

    assert {:ok, %{data: ^annotation, evidence: evidence}} =
             DocumentExtractor.extract_with_evidence(path, content_type: "application/pdf")

    assert is_map(evidence)
  end

  for {label, annotation} <- [
        {"null", nil},
        {"empty", ""},
        {"non-json", "pas du json"},
        {"off-schema", ~s({"document_type":"banana"})}
      ] do
    test "a #{label} annotation is invalid_response", %{path: path} do
      Req.Test.expect(__MODULE__, &respond(&1, unquote(annotation)))

      assert {:error, :invalid_response} =
               DocumentExtractor.extract(path, content_type: "application/pdf")
    end
  end

  test "accepts a quote annotation", %{path: path} do
    annotation = %{
      "document_type" => "quote",
      "quote_number" => "D-2026-014",
      "quote_date" => "2026-11-20",
      "expiry_date" => "2026-12-20",
      "vendor_name" => "Conciergerie",
      "customer_name" => "Client X",
      "total_amount" => 4200.0
    }

    Req.Test.expect(__MODULE__, &respond(&1, Jason.encode!(annotation)))

    assert {:ok, ^annotation} = DocumentExtractor.extract(path, content_type: "application/pdf")
  end

  test "the schema sent to mistral lists quote and its fields", %{path: path} do
    Req.Test.expect(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      schema = Jason.decode!(body)["document_annotation_format"]["json_schema"]["schema"]

      assert "quote" in schema["properties"]["document_type"]["enum"]
      assert schema["properties"]["quote_number"]["type"] == ["string", "null"]
      assert schema["properties"]["quote_date"]["type"] == ["string", "null"]
      assert schema["properties"]["expiry_date"]["type"] == ["string", "null"]
      assert Jason.decode!(body)["document_annotation_prompt"] =~ "quote"

      respond(conn, Jason.encode!(%{"document_type" => "unknown"}))
    end)

    assert {:ok, _} = DocumentExtractor.extract(path, content_type: "application/pdf")
  end

  test "the schema sent to mistral lists the vat fields", %{path: path} do
    Req.Test.expect(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      decoded = Jason.decode!(body)
      schema = decoded["document_annotation_format"]["json_schema"]["schema"]
      breakdown = schema["properties"]["tax_breakdown"]

      assert breakdown["type"] == ["array", "null"]

      for key <- ~w(rate taxable_amount tax_amount) do
        assert breakdown["items"]["properties"][key]["type"] == ["number", "null"]
      end

      assert schema["properties"]["vat_mention"]["enum"] ==
               ["none", "reverse_charge", "not_applicable_293b", "exempt", nil]

      assert decoded["document_annotation_prompt"] =~ "never invent a rate"
      assert decoded["document_annotation_prompt"] =~ "art. 293 B"

      respond(conn, Jason.encode!(%{"document_type" => "unknown"}))
    end)

    assert {:ok, _} = DocumentExtractor.extract(path, content_type: "application/pdf")
  end

  test "accepts an invoice annotation with two vat rates", %{path: path} do
    annotation = %{
      "document_type" => "invoice",
      "total_amount" => 32.5,
      "subtotal" => 28.18,
      "tax_amount" => 4.32,
      "tax_breakdown" => [
        %{"rate" => 10, "taxable_amount" => 18.18, "tax_amount" => 1.82},
        %{"rate" => 20, "taxable_amount" => 10.0, "tax_amount" => 2.5}
      ],
      "vat_mention" => "none"
    }

    Req.Test.expect(__MODULE__, &respond(&1, Jason.encode!(annotation)))

    assert {:ok, ^annotation} = DocumentExtractor.extract(path, content_type: "application/pdf")
  end

  test "a vat_mention outside the enum is invalid_response", %{path: path} do
    annotation = %{"document_type" => "invoice", "vat_mention" => "maybe"}
    Req.Test.expect(__MODULE__, &respond(&1, Jason.encode!(annotation)))

    assert {:error, :invalid_response} =
             DocumentExtractor.extract(path, content_type: "application/pdf")
  end

  test "null optional fields from the annotation are dropped, not rejected", %{path: path} do
    annotation = %{"document_type" => "invoice", "vendor_name" => "OVH", "due_date" => nil}
    Req.Test.expect(__MODULE__, &respond(&1, Jason.encode!(annotation)))

    assert {:ok, %{"document_type" => "invoice", "vendor_name" => "OVH"} = result} =
             DocumentExtractor.extract(path, content_type: "application/pdf")

    refute Map.has_key?(result, "due_date")
  end

  test "configured? follows the mistral key" do
    assert DocumentExtractor.configured?()
    Application.put_env(:backfill, MistralClient, api_key: "")
    refute DocumentExtractor.configured?()
  end
end
