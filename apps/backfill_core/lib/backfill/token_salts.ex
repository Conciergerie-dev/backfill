# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.TokenSalts do
  @moduledoc """
  Runtime-configurable salts for Phoenix.Token use sites.

  Phoenix tokens are still signed by the endpoint secret key base; these salts
  separate token domains and can be rotated independently per deployment.
  """

  @defaults %{
    browser_api: "browser-api-v1",
    bank_transfer_form_command: "bank_transfer_form_command_v1",
    bill_payment_form_command: "bill_payment_form_command_v1",
    company_switch: "company_switch",
    credit_memo_form_command: "credit_memo_form_command_v1",
    csv_export_download: "csv_export_download",
    deposit_form_command: "deposit_form_command_v1",
    email_unsubscribe: "email_unsubscribe",
    impersonation: "impersonation_context",
    invoice_form_command: "invoice_form_command_v1",
    invoice_payment: "invoice_payment",
    journal_entry_form_command: "journal_entry_form_command_v1",
    payment_form_command: "payment_form_command_v1",
    pdf_export_download: "pdf_export_download",
    refund_receipt_form_command: "refund_receipt_form_command_v1",
    sales_receipt_form_command: "sales_receipt_form_command_v1",
    storage_download: "storage_download",
    vendor_bill_form_command: "vendor_bill_form_command_v1",
    vendor_credit_form_command: "vendor_credit_form_command_v1"
  }

  @doc """
  Returns the salt for the given token domain.

  Runtime env vars take precedence and are named
  `BACKFILL_TOKEN_SALT_<DOMAIN>`, for example
  `BACKFILL_TOKEN_SALT_INVOICE_PAYMENT`.
  """
  @spec salt!(atom()) :: String.t()
  def salt!(key) when is_atom(key) do
    configured =
      key
      |> env_name()
      |> System.get_env()
      |> present_value()

    configured || config_value(key) || Map.fetch!(@defaults, key)
  end

  defp env_name(key) do
    key
    |> Atom.to_string()
    |> String.upcase()
    |> then(&"BACKFILL_TOKEN_SALT_#{&1}")
  end

  defp config_value(key) do
    config = Application.get_env(:backfill_core, :token_salts, %{})

    config
    |> Map.get(key)
    |> present_value()
    |> case do
      nil ->
        config
        |> Map.get(Atom.to_string(key))
        |> present_value()

      value ->
        value
    end
  end

  defp present_value(value) when is_binary(value) do
    value = String.trim(value)
    if value == "", do: nil, else: value
  end

  defp present_value(_value), do: nil
end
