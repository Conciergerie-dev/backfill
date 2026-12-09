# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbox.DocumentDirectionTest do
  use ExUnit.Case, async: true

  alias Backfill.Inbox.DocumentDirection

  @tenant %{name: "Conciergerie", legal_name: "Conciergerie Dev SAS"}

  test "a customer named like the company in upper case is a purchase" do
    assert DocumentDirection.infer(%{"customer_name" => "CONCIERGERIE DEV"}, @tenant) == :purchase
  end

  test "a customer with dotted legal form is a purchase" do
    assert DocumentDirection.infer(%{"customer_name" => "Conciergerie Dev S.A.S."}, @tenant) ==
             :purchase
  end

  test "accents and case are ignored" do
    assert DocumentDirection.infer(%{"customer_name" => "conciergérie"}, @tenant) == :purchase
  end

  test "a document issued by the company to someone else is a sale" do
    extracted = %{"vendor_name" => "Conciergerie Dev SAS", "customer_name" => "Client X"}
    assert DocumentDirection.infer(extracted, @tenant) == :sale
  end

  test "when neither party matches the document is a purchase" do
    assert DocumentDirection.infer(
             %{"vendor_name" => "OVH", "customer_name" => "Someone"},
             @tenant
           ) ==
             :purchase
  end

  test "when both parties match the document is a purchase" do
    extracted = %{"vendor_name" => "Conciergerie", "customer_name" => "Conciergerie"}
    assert DocumentDirection.infer(extracted, @tenant) == :purchase
  end

  test "a short vendor name matching part of the company name is not the company" do
    extracted = %{"vendor_name" => "Dev", "customer_name" => "Jean Martin"}
    assert DocumentDirection.infer(extracted, @tenant) == :purchase
  end

  test "a name inside another word does not match" do
    tenant = %{name: "Art", legal_name: nil}

    assert DocumentDirection.infer(%{"vendor_name" => "Martin", "customer_name" => "X"}, tenant) ==
             :purchase
  end

  test "a missing legal name and empty extracted names do not match" do
    tenant = %{name: "Conciergerie", legal_name: nil}

    assert DocumentDirection.infer(%{"vendor_name" => "", "customer_name" => nil}, tenant) ==
             :purchase

    assert DocumentDirection.infer(%{"vendor_name" => "SAS"}, tenant) == :purchase
  end
end
