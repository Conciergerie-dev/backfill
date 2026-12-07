# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.CanonicalContentTest do
  use ExUnit.Case, async: true

  alias Backfill.Provenance.CanonicalContent

  test "normalizes approved financial and temporal values deterministically" do
    atom_payload = %{
      amount: Decimal.new("125.00"),
      currency: "USD",
      document_date: ~D[2026-07-19],
      metadata: %{posting_class: "operating"}
    }

    string_payload = %{
      "metadata" => %{"posting_class" => "operating"},
      "document_date" => ~D[2026-07-19],
      "currency" => "USD",
      "amount" => Decimal.new("125")
    }

    assert CanonicalContent.hash("finance.expense", atom_payload) ==
             CanonicalContent.hash("finance.expense", string_payload)
  end

  test "excludes only the host provenance presentation envelope" do
    first = payload(%{"providerEventId" => "evt-1", "connectorVersion" => "1.0.0"})
    retry = payload(%{"providerEventId" => "evt-2", "connectorVersion" => "1.1.0"})

    assert CanonicalContent.hash("finance.expense", first) ==
             CanonicalContent.hash("finance.expense", retry)

    changed_business_metadata = put_in(first, ["metadata", "posting_class"], "investing")

    refute CanonicalContent.hash("finance.expense", first) ==
             CanonicalContent.hash("finance.expense", changed_business_metadata)

    only_provenance = %{"metadata" => %{"backfill" => %{"provenance" => %{"id" => "x"}}}}

    assert CanonicalContent.hash("finance.expense", only_provenance) ==
             CanonicalContent.hash("finance.expense", %{})
  end

  test "currency, amount, date, line identity, and account_id remain in the hash domain" do
    base = payload(%{})

    changes = [
      put_in(base, ["currency"], "EUR"),
      put_in(base, ["amount"], Decimal.new("126")),
      put_in(base, ["document_date"], ~D[2026-07-20]),
      put_in(base, ["lines", Access.at(0), "line_id"], "line-2"),
      put_in(base, ["lines", Access.at(0), "account_id"], Ecto.UUID.generate())
    ]

    base_hash = CanonicalContent.hash("finance.expense", base)

    assert Enum.all?(changes, fn change ->
             CanonicalContent.hash("finance.expense", change) != base_hash
           end)

    refute CanonicalContent.hash("finance.expense", base) ==
             CanonicalContent.hash("finance.invoice", base)
  end

  test "fails closed on unsupported values and normalized-key collisions" do
    assert_raise ArgumentError, fn ->
      CanonicalContent.hash("finance.expense", %{"pid" => self()})
    end

    assert_raise ArgumentError, ~r/both string and atom forms/, fn ->
      CanonicalContent.hash("finance.expense", %{"metadata" => %{}, metadata: %{}})
    end
  end

  defp payload(provenance) do
    %{
      "amount" => Decimal.new("125"),
      "currency" => "USD",
      "document_date" => ~D[2026-07-19],
      "lines" => [
        %{
          "line_id" => "line-1",
          "account_id" => "d59fda92-b178-4f50-a365-f063d2ef22d0",
          "amount" => Decimal.new("125")
        }
      ],
      "metadata" => %{
        "posting_class" => "operating",
        "backfill" => %{
          "provenance" => provenance
        }
      }
    }
  end
end
