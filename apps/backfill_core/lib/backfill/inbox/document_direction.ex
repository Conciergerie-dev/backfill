# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbox.DocumentDirection do
  @moduledoc """
  Tells whether an extracted invoice or quote was issued by the company (a sale) or
  received by it (a purchase), by comparing the extracted parties with the company names.
  """

  @legal_forms ~w(sas sasu sarl eurl sci sa snc ei)

  @spec infer(map(), %{name: String.t(), legal_name: String.t() | nil}) :: :sale | :purchase
  def infer(extracted, tenant) do
    names = [tenant.name, tenant.legal_name] |> Enum.map(&words/1) |> Enum.reject(&(&1 == []))

    if matches?(extracted["vendor_name"], names) and
         not matches?(extracted["customer_name"], names),
       do: :sale,
       else: :purchase
  end

  # Whole words only: the party is the start of a company name ("Conciergerie" for "Conciergerie Dev"),
  # or contains a company name ("Conciergerie Dev Paris"); "Dev" alone is not the company.
  defp matches?(party, names) do
    case words(party) do
      [] -> false
      party -> Enum.any?(names, &(List.starts_with?(&1, party) or contains_run?(party, &1)))
    end
  end

  defp contains_run?(words, run) when length(words) < length(run), do: false

  defp contains_run?([_ | rest] = words, run),
    do: List.starts_with?(words, run) or contains_run?(rest, run)

  defp words(name), do: name |> normalize() |> String.split()

  defp normalize(name) when is_binary(name) do
    name
    |> :unicode.characters_to_nfd_binary()
    |> String.replace(~r/\p{Mn}/u, "")
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9\s]/, "")
    |> String.split()
    |> Enum.reject(&(&1 in @legal_forms))
    |> Enum.join(" ")
  end

  defp normalize(_name), do: ""
end
