# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.PaymentMethodType do
  @moduledoc """
  Normalizes provider/payment-source method strings into Backfill's canonical
  payment method discriminator.
  """

  alias Backfill.Canonical.Document, as: CanonicalDoc

  @types ~w(check credit_card ach cash wire other)

  @spec types() :: [String.t()]
  def types, do: @types

  @spec from_payload(map()) :: String.t() | nil
  def from_payload(payload) when is_map(payload) do
    explicit = CanonicalDoc.get_field(payload, :payment_method_type)
    legacy = CanonicalDoc.get_field(payload, :payment_method)

    normalize(explicit || legacy)
  end

  @spec normalize(term()) :: String.t() | nil
  def normalize(nil), do: nil
  def normalize(value) when is_atom(value), do: value |> Atom.to_string() |> normalize()

  def normalize(value) do
    value
    |> to_string()
    |> String.trim()
    |> String.downcase()
    |> String.replace(~r/[\s-]+/, "_")
    |> normalize_token()
  end

  defp normalize_token(""), do: nil
  defp normalize_token(token) when token in @types, do: token

  defp normalize_token(token) when token in ~w(card creditcard debit_card debitcard),
    do: "credit_card"

  defp normalize_token(token) when token in ~w(cheque paper_check), do: "check"

  defp normalize_token(token)
       when token in ~w(bank_transfer us_bank_account sepa_debit ach_debit ach_credit eft direct_debit),
       do: "ach"

  defp normalize_token(token) when token in ~w(bank_wire wire_transfer), do: "wire"
  defp normalize_token(_token), do: "other"
end
