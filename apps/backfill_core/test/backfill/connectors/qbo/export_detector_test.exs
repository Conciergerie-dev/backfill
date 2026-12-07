# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Qbo.ExportDetectorTest do
  use ExUnit.Case, async: true

  alias Backfill.Connectors.Qbo.ExportDetector

  describe "detect/1" do
    test "detects journal entry export with high confidence" do
      headers = ["Num", "Date", "Account", "Debit", "Credit", "Memo", "Name"]

      assert {:ok, :journal_entry, %{confidence: :high, matched_columns: matched}} =
               ExportDetector.detect(headers)

      assert "num" in matched
      assert "date" in matched
      assert "account" in matched
      assert "debit" in matched
      assert "credit" in matched
    end

    test "detects journal entry with different casing" do
      headers = ["NUM", "DATE", "ACCOUNT", "DEBIT", "CREDIT"]

      assert {:ok, :journal_entry, %{confidence: :high}} = ExportDetector.detect(headers)
    end

    test "detects invoice/payment export" do
      headers = ["Transaction Type", "Num", "Date", "Customer", "Amount", "Balance"]

      assert {:ok, :invoice, %{confidence: confidence}} = ExportDetector.detect(headers)
      assert confidence in [:high, :medium]
    end

    test "detects expense export" do
      headers = ["Date", "Account", "Amount", "Vendor", "Memo", "Payment Account"]

      assert {:ok, :expense, %{confidence: confidence}} = ExportDetector.detect(headers)
      assert confidence in [:high, :medium]
    end

    test "detects bill export" do
      headers = ["Date", "Vendor", "Amount", "Due Date", "Account", "Memo"]

      assert {:ok, :bill, %{confidence: confidence}} = ExportDetector.detect(headers)
      assert confidence in [:high, :medium]
    end

    test "detects bank transaction export" do
      headers = ["Date", "Description", "Amount", "Balance", "Type"]

      assert {:ok, :bank_transaction, %{confidence: confidence}} = ExportDetector.detect(headers)
      assert confidence in [:high, :medium]
    end

    test "returns unknown for unrecognized headers" do
      headers = ["Foo", "Bar", "Baz"]

      assert {:ok, :unknown, %{confidence: :low}} = ExportDetector.detect(headers)
    end

    test "handles headers with extra whitespace" do
      headers = ["  Num  ", "Date ", " Account", "Debit", "Credit"]

      assert {:ok, :journal_entry, _} = ExportDetector.detect(headers)
    end

    test "handles headers with underscores and dashes" do
      headers = ["transaction_type", "date", "customer", "amount"]

      assert {:ok, :invoice, _} = ExportDetector.detect(headers)
    end
  end

  describe "matches_type?/2" do
    test "returns true when headers match type with sufficient confidence" do
      je_headers = ["Num", "Date", "Account", "Debit", "Credit"]
      assert ExportDetector.matches_type?(je_headers, :journal_entry) == true
    end

    test "returns false when headers don't match type" do
      je_headers = ["Num", "Date", "Account", "Debit", "Credit"]
      assert ExportDetector.matches_type?(je_headers, :invoice) == false
    end

    test "returns false for unknown headers" do
      unknown_headers = ["Foo", "Bar"]
      assert ExportDetector.matches_type?(unknown_headers, :journal_entry) == false
    end
  end

  describe "column_patterns/1" do
    test "returns patterns for journal entry" do
      {required, optional} = ExportDetector.column_patterns(:journal_entry)

      assert "num" in required
      assert "date" in required
      assert "account" in required
      assert "debit" in optional
      assert "credit" in optional
    end

    test "returns patterns for invoice" do
      {required, optional} = ExportDetector.column_patterns(:invoice)

      assert "transaction type" in required
      assert "date" in required
      assert "customer" in optional
    end

    test "returns empty patterns for unknown type" do
      assert ExportDetector.column_patterns(:unknown) == {[], []}
    end
  end

  describe "type_label/1" do
    test "returns human readable labels" do
      assert ExportDetector.type_label(:journal_entry) == "Journal Entry"
      assert ExportDetector.type_label(:invoice) == "Invoice / Payment"
      assert ExportDetector.type_label(:expense) == "Expense"
      assert ExportDetector.type_label(:bill) == "Bill"
      assert ExportDetector.type_label(:bank_transaction) == "Bank Transaction"
      assert ExportDetector.type_label(:unknown) == "Unknown"
    end
  end

  describe "detect_file/2" do
    test "detects type from CSV file" do
      csv_content = """
      Num,Date,Account,Debit,Credit,Memo
      JE001,2024-01-15,Cash,1000,,Opening balance
      """

      path = Path.join(System.tmp_dir!(), "test_je_#{:rand.uniform(100_000)}.csv")
      File.write!(path, csv_content)

      try do
        assert {:ok, :journal_entry, %{confidence: :high}} = ExportDetector.detect_file(path)
      after
        File.rm(path)
      end
    end

    test "returns unknown for empty file" do
      path = Path.join(System.tmp_dir!(), "test_empty_#{:rand.uniform(100_000)}.csv")
      File.write!(path, "")

      try do
        assert {:ok, :unknown, %{confidence: :low}} = ExportDetector.detect_file(path)
      after
        File.rm(path)
      end
    end
  end
end
