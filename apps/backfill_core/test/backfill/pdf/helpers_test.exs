# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.PDF.HelpersTest do
  use ExUnit.Case, async: true

  alias Backfill.PDF.Helpers

  # ==========================================================================
  # format_amount/2 (with currency)
  # ==========================================================================

  describe "format_amount/2" do
    test "returns dash for nil amount" do
      assert Helpers.format_amount(nil, "USD") == "—"
    end

    test "formats with USD symbol" do
      assert Helpers.format_amount(Decimal.new("50.00"), "USD") == "\\$50.00 USD"
    end

    test "formats with EUR symbol" do
      assert Helpers.format_amount(Decimal.new("50.00"), "EUR") == "€50.00 EUR"
    end

    test "formats with GBP symbol" do
      assert Helpers.format_amount(Decimal.new("50.00"), "GBP") == "£50.00 GBP"
    end

    test "formats with CAD symbol" do
      assert Helpers.format_amount(Decimal.new("50.00"), "CAD") == "CA\\$50.00 CAD"
    end

    test "formats with AUD symbol" do
      assert Helpers.format_amount(Decimal.new("50.00"), "AUD") == "A\\$50.00 AUD"
    end

    test "uses zero- and three-decimal ISO exponents" do
      assert Helpers.format_amount(Decimal.new("50.5"), "JPY") == "50 JPY"
      assert Helpers.format_amount(Decimal.new("50.5555"), "KWD") == "50.556 KWD"
    end
  end

  # ==========================================================================
  # currency_symbol/1
  # ==========================================================================

  describe "currency_symbol/1" do
    test "returns \\$ for USD" do
      assert Helpers.currency_symbol("USD") == "\\$"
    end

    test "returns € for EUR" do
      assert Helpers.currency_symbol("EUR") == "€"
    end

    test "returns £ for GBP" do
      assert Helpers.currency_symbol("GBP") == "£"
    end

    test "returns empty string for unknown currency" do
      assert Helpers.currency_symbol("JPY") == ""
    end
  end

  # ==========================================================================
  # format_date/1
  # ==========================================================================

  describe "format_date/1" do
    test "returns dash for nil" do
      assert Helpers.format_date(nil) == "—"
    end

    test "formats Date" do
      assert Helpers.format_date(~D[2025-01-22]) == "January 22, 2025"
    end

    test "formats DateTime by extracting date" do
      assert Helpers.format_date(~U[2025-07-04 15:00:00Z]) == "July 04, 2025"
    end

    test "returns dash for non-date" do
      assert Helpers.format_date("not a date") == "—"
    end
  end

  # ==========================================================================
  # format_datetime/1
  # ==========================================================================

  describe "format_datetime/1" do
    test "formats DateTime with time and UTC" do
      result = Helpers.format_datetime(~U[2025-01-22 10:30:00Z])
      assert result =~ "January 22, 2025"
      assert result =~ "10:30"
      assert result =~ "UTC"
    end

    test "returns dash for nil" do
      assert Helpers.format_datetime(nil) == "—"
    end

    test "returns dash for non-DateTime" do
      assert Helpers.format_datetime("not a datetime") == "—"
    end
  end

  # ==========================================================================
  # escape/1
  # ==========================================================================

  describe "escape/1" do
    test "escapes backslashes" do
      assert Helpers.escape("a\\b") == ~S|#text("a\\b")|
    end

    test "escapes hash signs" do
      assert Helpers.escape("#heading") == ~S|#text("#heading")|
    end

    test "escapes square brackets" do
      assert Helpers.escape("[text]") == ~S|#text("[text]")|
    end

    test "escapes double quotes" do
      assert Helpers.escape(~s(say "hi")) == ~S|#text("say \"hi\"")|
    end

    test "escapes dollar signs" do
      assert Helpers.escape("$100") == ~S|#text("$100")|
    end

    test "escapes multiple special chars" do
      assert Helpers.escape("#[$]") == ~S|#text("#[$]")|
    end

    test "preserves unicode and encodes control characters inside the string" do
      assert Helpers.escape("Café 東京\n\t\r\0") == ~S|#text("Café 東京\u{A}\u{9}\u{D}\u{0}")|
    end

    test "returns empty string for nil" do
      assert Helpers.escape(nil) == ""
    end

    test "returns empty string for non-binary" do
      assert Helpers.escape(123) == ""
    end
  end

  describe "render_to_pdf/2" do
    test "does not evaluate EEx in an already rendered document" do
      # An unbound template variable must remain ordinary invoice text.
      markup = ~S|#text("Invoice <%= missing_invoice_reference %>")|

      assert {:ok, "%PDF-" <> _} = Helpers.render_to_pdf(markup)
    end

    test "renders syntax, quotes, backslashes, and unicode as literal text" do
      text = ~S|] #undefined_invoice_function() [ @missing_label $5 _name_ /* "quoted" \ Café 東京|

      assert {:ok, "%PDF-" <> _} = Helpers.render_to_pdf("[#{Helpers.escape(text)}]")
    end

    @tag :tmp_dir
    @tag :capture_log
    test "restricts file reads to explicit assets even when a root override is supplied", %{
      tmp_dir: tmp_dir
    } do
      File.write!(Path.join(tmp_dir, "fixture.txt"), "A harmless PDF fixture")
      markup = ~S|#text(read("fixture.txt"))|

      assert {:error, _} = Helpers.render_to_pdf(markup, root_dir: tmp_dir)

      assert {:ok, "%PDF-" <> _} =
               Helpers.render_to_pdf(markup,
                 root_dir: tmp_dir,
                 assets: %{"fixture.txt" => "An explicitly supplied PDF asset"}
               )
    end
  end
end
