# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.DocumentExtractor do
  @moduledoc """
  Extracts structured data from uploaded documents (invoices, receipts, bank statements)
  using Mistral's OCR endpoint with a JSON-schema document annotation.

  Returns structured data that can be reviewed in the inbox before creating accounting records.
  """

  alias Backfill.DocumentExtractionEvidence
  alias Backfill.LedgerCI.CanonicalJSON
  alias Backfill.MistralClient

  require Logger

  @extraction_schema_version 3

  @extraction_tool %{
    name: "extract_document_data",
    description:
      "Extract structured financial data from the document. Identify the document type and extract all relevant fields.",
    input_schema: %{
      type: "object",
      required: ["document_type"],
      properties: %{
        document_type: %{
          type: "string",
          enum: ["invoice", "receipt", "bank_statement", "quote", "unknown"],
          description: "The type of financial document"
        },
        confidence: %{
          type: "string",
          enum: ["high", "medium", "low"],
          description: "Confidence level in the extraction accuracy"
        },
        # Invoice fields
        vendor_name: %{
          type: "string",
          description: "The party issuing the invoice (Remit To / From)"
        },
        customer_name: %{
          type: "string",
          description: "The party being billed (Bill To / Ship To)"
        },
        invoice_number: %{type: "string", description: "Invoice number/ID"},
        # Quote fields (a quote reuses vendor_name, customer_name, amounts and line_items)
        quote_number: %{type: "string", description: "Quote/estimate number"},
        quote_date: %{type: "string", description: "Quote date (ISO 8601)"},
        expiry_date: %{type: "string", description: "Date the quote expires (ISO 8601)"},
        invoice_date: %{type: "string", description: "Invoice date (ISO 8601)"},
        due_date: %{type: "string", description: "Payment due date (ISO 8601)"},
        terms: %{
          type: "string",
          description:
            "Payment terms as extracted (e.g., '15', 'Net 30', 'Due on Receipt'). Return the raw value."
        },
        currency: %{type: "string", description: "Currency code (e.g., USD)"},
        total_amount: %{type: "number", description: "Total invoice amount"},
        subtotal: %{type: "number", description: "Amount before tax, for invoices and receipts"},
        tax_amount: %{type: "number", description: "Total tax, for invoices and receipts"},
        tax_breakdown: %{
          type: "array",
          description: "VAT summary per rate, as printed on the document",
          items: %{
            type: "object",
            properties: %{
              rate: %{type: "number", description: "VAT rate in percent (20, 10, 5.5, 2.1)"},
              taxable_amount: %{type: "number", description: "Amount before tax at this rate"},
              tax_amount: %{type: "number", description: "VAT at this rate"}
            }
          }
        },
        vat_mention: %{
          type: "string",
          enum: ["none", "reverse_charge", "not_applicable_293b", "exempt"],
          description: "VAT mention printed on the document"
        },
        notes: %{type: "string", description: "Additional notes or memo on the document"},
        line_items: %{
          type: "array",
          description: "Line items on the invoice",
          items: %{
            type: "object",
            properties: %{
              description: %{type: "string"},
              quantity: %{type: "number"},
              unit_price: %{type: "number"},
              amount: %{type: "number"}
            }
          }
        },
        # Receipt fields
        merchant_name: %{type: "string", description: "Merchant/store name"},
        receipt_date: %{type: "string", description: "Receipt date (ISO 8601)"},
        receipt_total: %{type: "number", description: "Total receipt amount"},
        category: %{type: "string", description: "Expense category suggestion"},
        payment_method: %{
          type: "string",
          description: "Payment method (cash, credit, debit, etc.)"
        },
        # Bank statement fields
        account_name: %{type: "string", description: "Bank account name"},
        account_number_last4: %{type: "string", description: "Last 4 digits of account number"},
        statement_period_start: %{
          type: "string",
          description: "Statement period start date (ISO 8601)"
        },
        statement_period_end: %{
          type: "string",
          description: "Statement period end date (ISO 8601)"
        },
        beginning_balance: %{type: "number", description: "Beginning balance"},
        ending_balance: %{type: "number", description: "Ending balance"},
        transactions: %{
          type: "array",
          description: "Transactions in the statement",
          items: %{
            type: "object",
            properties: %{
              date: %{type: "string", description: "Transaction date (ISO 8601)"},
              description: %{type: "string"},
              amount: %{type: "number", description: "Positive for deposits, negative for debits"},
              type: %{
                type: "string",
                enum: ["debit", "credit"],
                description: "Transaction type"
              }
            }
          }
        }
      }
    }
  }

  @extraction_schema @extraction_tool.input_schema
                     |> Jason.encode!()
                     |> Jason.decode!()
                     |> ExJsonSchema.Schema.resolve()

  @system_prompt """
  You are a financial document extraction assistant. Analyze the uploaded document and extract
  all structured financial data matching the extract_document_data schema.

  Guidelines:
  - Identify the document type: invoice, receipt, bank_statement, quote, or unknown
  - A quote ("Devis", estimate) proposes a price without billing it; vendor_name is its issuer
  - Extract ALL relevant fields for the identified document type
  - Dates should be in ISO 8601 format (YYYY-MM-DD)
  - Amounts should be numbers (not strings), without currency symbols
  - For bank statements, extract all visible transactions
  - For invoices:
    - Extract all line items with description, quantity, unit_price, and amount
    - vendor_name = the party issuing/sending the invoice (Remit To, From, Seller)
    - customer_name = the party being billed (Bill To, Ship To, Buyer)
    - Extract payment terms as-is from the document
    - Extract any additional notes or memo text
  - Set confidence to "high" if the document is clear and all fields are readable,
    "medium" if some fields are uncertain, "low" if the document is unclear
  - Documents are often French: "Facture" is an invoice, "Reçu"/"Ticket" a receipt
  - Amounts written "1 234,56 €" are numbers (1234.56); dates written DD/MM/YYYY become YYYY-MM-DD
  - VAT, for invoices and receipts:
    - Fill subtotal (before tax), tax_amount (total VAT) and the total
    - When the document prints a VAT summary per rate, fill tax_breakdown with one entry per
      rate (rate in percent: 20, 10, 5.5, 2.1), its amount before tax and its VAT
    - Only report rates printed on the document: never invent a rate
    - vat_mention: "Autoliquidation" -> reverse_charge; "TVA non applicable, art. 293 B du CGI"
      -> not_applicable_293b; "Exonération" or "exonéré" -> exempt; otherwise none
  """

  @doc """
  Extract structured data from a document file.

  ## Options
    - `:content_type` - MIME type of the file (required)

  Returns `{:ok, extracted_data}` or `{:error, reason}`.
  """
  @spec extract(String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def extract(file_path, opts \\ []) do
    with {:ok, %{data: data}} <- extract_with_evidence(file_path, opts) do
      {:ok, data}
    end
  end

  @doc "Extracts structured data together with the exact model/schema/result evidence."
  @spec extract_with_evidence(String.t(), keyword()) ::
          {:ok, %{data: map(), evidence: map()}} | {:error, term()}
  def extract_with_evidence(file_path, opts \\ []) do
    content_type = Keyword.fetch!(opts, :content_type)
    document_type_hint = Keyword.get(opts, :document_type_hint)
    model = MistralClient.model()

    with {:ok, file_data} <- File.read(file_path),
         {:ok, response} <- call_api(file_data, content_type, document_type_hint),
         {:ok, data} <- parse_extraction_result(response) do
      {:ok,
       %{
         data: data,
         evidence:
           DocumentExtractionEvidence.extraction(
             data,
             model,
             extraction_schema_digest(),
             document_type_hint
           )
       }}
    end
  end

  @doc "True when the extraction provider is configured."
  @spec configured?() :: boolean()
  def configured?, do: MistralClient.configured?()

  defp call_api(file_data, content_type, document_type_hint) do
    MistralClient.ocr(%{content_type: content_type, data: file_data},
      body: %{
        document_annotation_format: %{
          type: "json_schema",
          json_schema: %{
            name: @extraction_tool.name,
            schema: request_schema(@extraction_tool.input_schema),
            strict: true
          }
        },
        document_annotation_prompt: annotation_prompt(document_type_hint)
      }
    )
  end

  # Fork: Mistral skips most fields left optional, so each one is required and may be null.
  defp request_schema(%{type: "object", properties: properties} = schema) do
    required = Map.get(schema, :required, [])

    properties =
      Map.new(properties, fn {key, field} ->
        field = request_schema(field)
        {key, if(to_string(key) in required, do: field, else: nullable(field))}
      end)

    Map.merge(schema, %{
      properties: properties,
      required: Map.keys(properties),
      additionalProperties: false
    })
  end

  defp request_schema(%{type: "array", items: items} = schema),
    do: %{schema | items: request_schema(items)}

  defp request_schema(schema), do: schema

  defp nullable(%{enum: values} = schema),
    do: %{schema | type: [schema.type, "null"], enum: values ++ [nil]}

  defp nullable(schema), do: %{schema | type: [schema.type, "null"]}

  defp annotation_prompt(nil), do: @system_prompt

  defp annotation_prompt(hint) do
    @system_prompt <>
      "\nThe user expects this document to be #{a_or_an(hint)} #{hint}. " <>
      "Prioritize #{hint} extraction fields, but still identify the actual document type if it differs."
  end

  defp parse_extraction_result(%{"document_annotation" => annotation})
       when is_binary(annotation) do
    with {:ok, data} when is_map(data) <- Jason.decode(annotation),
         data = drop_nulls(data),
         :ok <- ExJsonSchema.Validator.validate(@extraction_schema, data) do
      {:ok, data}
    else
      _invalid -> {:error, :invalid_response}
    end
  end

  defp parse_extraction_result(_response) do
    Logger.warning("Document extraction returned no structured annotation")
    {:error, :invalid_response}
  end

  # Structured outputs may answer an absent optional field with null; absent is what the schema means.
  defp drop_nulls(map) when is_map(map),
    do: for({key, value} <- map, not is_nil(value), into: %{}, do: {key, drop_nulls(value)})

  defp drop_nulls(list) when is_list(list), do: Enum.map(list, &drop_nulls/1)
  defp drop_nulls(value), do: value

  defp a_or_an(word) when is_binary(word) do
    if String.starts_with?(word, ["a", "e", "i", "o", "u"]), do: "an", else: "a"
  end

  defp extraction_schema_digest do
    CanonicalJSON.sha256(%{
      "schema_version" => @extraction_schema_version,
      "system_prompt" => @system_prompt,
      "tool" => @extraction_tool
    })
  end
end
