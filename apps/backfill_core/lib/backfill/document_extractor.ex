# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.DocumentExtractor do
  @moduledoc """
  Extracts structured data from uploaded documents (invoices, receipts, bank statements)
  using Claude's vision/PDF capabilities.

  Returns structured data that can be reviewed in the inbox before creating accounting records.
  """

  alias Backfill.AnthropicClient
  alias Backfill.DocumentExtractionEvidence
  alias Backfill.LedgerCI.CanonicalJSON

  require Logger

  @default_extraction_model "claude-sonnet-4-6"
  @extraction_schema_version 1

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
          enum: ["invoice", "receipt", "bank_statement", "unknown"],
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
        invoice_date: %{type: "string", description: "Invoice date (ISO 8601)"},
        due_date: %{type: "string", description: "Payment due date (ISO 8601)"},
        terms: %{
          type: "string",
          description:
            "Payment terms as extracted (e.g., '15', 'Net 30', 'Due on Receipt'). Return the raw value."
        },
        currency: %{type: "string", description: "Currency code (e.g., USD)"},
        total_amount: %{type: "number", description: "Total invoice amount"},
        subtotal: %{type: "number", description: "Subtotal before tax"},
        tax_amount: %{type: "number", description: "Tax amount"},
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
  all structured financial data using the extract_document_data tool.

  Guidelines:
  - Identify the document type: invoice, receipt, bank_statement, or unknown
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
  - Always use the extract_document_data tool to return your results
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
    model = extraction_model()

    with {:ok, file_data} <- File.read(file_path),
         {:ok, message} <- build_message(file_data, content_type, document_type_hint),
         {:ok, response} <- call_api(message, model),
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

  defp build_message(file_data, content_type, document_type_hint) do
    base64_data = Base.encode64(file_data)

    content_block =
      if String.starts_with?(content_type, "image/") do
        %{
          type: "image",
          source: %{
            type: "base64",
            media_type: content_type,
            data: base64_data
          }
        }
      else
        %{
          type: "document",
          source: %{
            type: "base64",
            media_type: content_type,
            data: base64_data
          }
        }
      end

    user_text =
      case document_type_hint do
        nil ->
          "Extract all structured financial data from this document using the extract_document_data tool."

        hint ->
          "The user expects this document to be #{a_or_an(hint)} #{hint}. " <>
            "Prioritize #{hint} extraction fields, but still identify the actual document type if it differs. " <>
            "Extract all structured financial data using the extract_document_data tool."
      end

    message = [
      %{
        role: "user",
        content: [
          content_block,
          %{
            type: "text",
            text: user_text
          }
        ]
      }
    ]

    {:ok, message}
  end

  defp call_api(message, model) do
    AnthropicClient.message(message,
      model: model,
      system: @system_prompt,
      tools: [@extraction_tool],
      max_tokens: 4096
    )
  end

  defp parse_extraction_result(%{content: content}) do
    case Enum.find(content, &(&1.type == :tool_use && &1.name == "extract_document_data")) do
      %{input: input} when is_map(input) ->
        case ExJsonSchema.Validator.validate(@extraction_schema, input) do
          :ok -> {:ok, input}
          {:error, _details} -> {:error, :invalid_response}
        end

      nil ->
        Logger.warning("Document extraction returned no structured tool result")
        {:error, :no_tool_use_response}
    end
  end

  defp parse_extraction_result(_), do: {:error, :invalid_response}

  defp a_or_an(word) when is_binary(word) do
    if String.starts_with?(word, ["a", "e", "i", "o", "u"]), do: "an", else: "a"
  end

  defp extraction_model do
    Application.get_env(:backfill_core, __MODULE__, [])[:model] ||
      System.get_env("ANTHROPIC_DOCUMENT_EXTRACTION_MODEL") ||
      @default_extraction_model
  end

  defp extraction_schema_digest do
    CanonicalJSON.sha256(%{
      "schema_version" => @extraction_schema_version,
      "system_prompt" => @system_prompt,
      "tool" => @extraction_tool
    })
  end
end
