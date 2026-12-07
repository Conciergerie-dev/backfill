# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Addresses.CountryCodeTest do
  use ExUnit.Case, async: true

  alias Backfill.Addresses.CountryCode

  describe "resolve/1" do
    test "maps common long-form names to ISO 3166-1 alpha-2" do
      assert CountryCode.resolve("United States") == "US"
      assert CountryCode.resolve("united states") == "US"
      assert CountryCode.resolve("UNITED STATES") == "US"
      assert CountryCode.resolve("Canada") == "CA"
      assert CountryCode.resolve("Germany") == "DE"
      assert CountryCode.resolve("United Kingdom") == "GB"
      assert CountryCode.resolve("Great Britain") == "GB"
      assert CountryCode.resolve("New Zealand") == "NZ"
      assert CountryCode.resolve("South Korea") == "KR"
      assert CountryCode.resolve("Brasil") == "BR"
    end

    test "maps common aliases to their canonical code" do
      assert CountryCode.resolve("USA") == "US"
      assert CountryCode.resolve("U.S.") == "US"
      assert CountryCode.resolve("U.S.A.") == "US"
      assert CountryCode.resolve("UK") == "GB"
      assert CountryCode.resolve("U.K.") == "GB"
      assert CountryCode.resolve("UAE") == "AE"
      assert CountryCode.resolve("Holland") == "NL"
    end

    test "passes through valid alpha-2 codes regardless of case" do
      assert CountryCode.resolve("US") == "US"
      assert CountryCode.resolve("us") == "US"
      assert CountryCode.resolve("fr") == "FR"
      assert CountryCode.resolve("DE") == "DE"
    end

    test "trims surrounding whitespace" do
      assert CountryCode.resolve("  United States  ") == "US"
      assert CountryCode.resolve("\tUSA\n") == "US"
    end

    test "returns nil for unknown or blank input" do
      assert CountryCode.resolve("Atlantis") == nil
      assert CountryCode.resolve("Fooland") == nil
      assert CountryCode.resolve("") == nil
      assert CountryCode.resolve(nil) == nil
      assert CountryCode.resolve("   ") == nil
    end

    test "returns nil for non-string input" do
      assert CountryCode.resolve(123) == nil
      assert CountryCode.resolve(:us) == nil
      assert CountryCode.resolve(%{}) == nil
    end

    test "does not pad short unknown strings to alpha-2" do
      assert CountryCode.resolve("Z") == nil
      assert CountryCode.resolve("X9") == nil
      assert CountryCode.resolve("1A") == nil
    end
  end

  describe "resolve!/1" do
    test "returns the code on success" do
      assert CountryCode.resolve!("United States") == "US"
      assert CountryCode.resolve!("ca") == "CA"
    end

    test "raises ArgumentError on unknown input" do
      assert_raise ArgumentError, ~r/unknown country/, fn ->
        CountryCode.resolve!("Atlantis")
      end

      assert_raise ArgumentError, ~r/unknown country/, fn ->
        CountryCode.resolve!("")
      end
    end
  end
end
