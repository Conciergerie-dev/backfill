# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillQonto.Attachments do
  @moduledoc """
  The attachments (receipts, invoices) of one Qonto transaction.

  Each one carries a presigned URL valid for 30 minutes: download it right after listing.
  """

  alias Backfill.Connectors.{Context, Error}

  @origin "https://thirdparty.qonto.com"
  @id ~r/\A[A-Za-z0-9-]{1,64}\z/

  @spec list(Context.t(), String.t()) :: {:ok, [map()]} | {:error, Error.t()}
  def list(context, transaction_id) when is_binary(transaction_id) do
    if Regex.match?(@id, transaction_id) do
      fetch(context, transaction_id)
    else
      invalid(:invalid_config, "Invalid Qonto transaction identifier.")
    end
  end

  defp fetch(context, transaction_id) do
    url = "#{@origin}/v2/transactions/#{transaction_id}/attachments"

    case Context.request(context, %{url: url, params: %{}}) do
      {:ok, %{status: status, body: %{"attachments" => items}}}
      when status in 200..299 and is_list(items) ->
        attachments(items)

      {:error, %Error{} = error} ->
        {:error, error}

      _response ->
        invalid(:invalid_payload, "Qonto returned an invalid attachment list.")
    end
  end

  defp attachments(items) do
    Enum.reduce_while(items, {:ok, []}, fn item, {:ok, acc} ->
      case attachment(item) do
        {:ok, attachment} -> {:cont, {:ok, acc ++ [attachment]}}
        :error -> {:halt, invalid(:invalid_payload, "Qonto returned an invalid attachment.")}
      end
    end)
  end

  defp attachment(%{"id" => id, "url" => "https://" <> _ = url} = item)
       when is_binary(id) and id != "" do
    {:ok,
     %{
       id: id,
       file_name: string(item["file_name"]),
       content_type: string(item["file_content_type"]),
       url: url
     }}
  end

  defp attachment(_item), do: :error

  defp string(value) when is_binary(value), do: value
  defp string(_value), do: nil

  defp invalid(kind, message), do: {:error, %Error{kind: kind, message: message}}
end
