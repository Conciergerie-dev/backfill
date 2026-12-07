# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.VersionDiffTest do
  use ExUnit.Case, async: true

  alias Backfill.Documents.VersionDiff

  describe "changed?/2" do
    test "returns false for identical payloads" do
      payload = %{"total_amount" => "100.00", "currency" => "USD"}
      refute VersionDiff.changed?(payload, payload)
    end

    test "returns true for different payloads" do
      old = %{"total_amount" => "100.00"}
      new = %{"total_amount" => "150.00"}
      assert VersionDiff.changed?(old, new)
    end

    test "returns true when old is nil" do
      assert VersionDiff.changed?(nil, %{"total_amount" => "100.00"})
    end

    test "returns true when new is nil" do
      assert VersionDiff.changed?(%{"total_amount" => "100.00"}, nil)
    end

    test "returns false when both are nil" do
      refute VersionDiff.changed?(nil, nil)
    end
  end

  describe "compute_summary/3" do
    test "returns empty map when old_payload is nil" do
      assert VersionDiff.compute_summary(nil, %{"total_amount" => "100"}) == %{}
    end

    test "returns empty map when new_payload is nil" do
      assert VersionDiff.compute_summary(%{"total_amount" => "100"}, nil) == %{}
    end

    test "includes schema version v=1" do
      old = %{"total_amount" => "100.00", "currency" => "USD", "lines" => []}
      new = %{"total_amount" => "150.00", "currency" => "USD", "lines" => []}

      summary = VersionDiff.compute_summary(old, new)

      assert summary["v"] == 1
    end

    test "computes total_delta correctly" do
      old = %{"total_amount" => "100.00", "currency" => "USD", "lines" => []}
      new = %{"total_amount" => "150.00", "currency" => "USD", "lines" => []}

      summary = VersionDiff.compute_summary(old, new)

      assert summary["total_delta"] == "50"
      assert summary["currency"] == "USD"
    end

    test "computes negative delta when amount decreases" do
      old = %{"total_amount" => "200.00", "currency" => "USD", "lines" => []}
      new = %{"total_amount" => "150.00", "currency" => "USD", "lines" => []}

      summary = VersionDiff.compute_summary(old, new)

      assert summary["total_delta"] == "-50"
    end

    test "tracks changed header fields" do
      old = %{
        "status" => "pending",
        "total_amount" => "100.00",
        "currency" => "USD",
        "lines" => []
      }

      new = %{"status" => "paid", "total_amount" => "100.00", "currency" => "USD", "lines" => []}

      summary = VersionDiff.compute_summary(old, new)

      assert "status" in summary["changed_fields"]
      assert summary["counts"]["fields"] >= 1
    end

    test "counts added lines" do
      old = %{"lines" => [], "currency" => "USD", "total_amount" => "0"}

      new = %{
        "lines" => [
          %{"line_ref" => "line_1", "amount" => "50.00"}
        ],
        "currency" => "USD",
        "total_amount" => "50"
      }

      summary = VersionDiff.compute_summary(old, new)

      assert summary["counts"]["lines_added"] == 1
      assert summary["counts"]["lines_removed"] == 0
    end

    test "counts removed lines" do
      old = %{
        "lines" => [
          %{"line_ref" => "line_1", "amount" => "50.00"}
        ],
        "currency" => "USD",
        "total_amount" => "50"
      }

      new = %{"lines" => [], "currency" => "USD", "total_amount" => "0"}

      summary = VersionDiff.compute_summary(old, new)

      assert summary["counts"]["lines_removed"] == 1
      assert summary["counts"]["lines_added"] == 0
    end

    test "counts modified lines" do
      old = %{
        "lines" => [
          %{"line_ref" => "line_1", "amount" => "50.00", "description" => "Item A"}
        ],
        "currency" => "USD",
        "total_amount" => "50"
      }

      new = %{
        "lines" => [
          %{"line_ref" => "line_1", "amount" => "75.00", "description" => "Item A"}
        ],
        "currency" => "USD",
        "total_amount" => "75"
      }

      summary = VersionDiff.compute_summary(old, new)

      assert summary["counts"]["lines_modified"] == 1
    end
  end

  describe "compute_detail/3" do
    test "returns field changes with types" do
      old = %{"status" => "pending", "total_amount" => "100.00", "lines" => []}
      new = %{"status" => "paid", "total_amount" => "150.00", "lines" => []}

      detail = VersionDiff.compute_detail(old, new)

      status_change = Enum.find(detail.fields, &(&1.field == "status"))
      assert status_change.type == "modified"
      assert status_change.old == "pending"
      assert status_change.new == "paid"

      amount_change = Enum.find(detail.fields, &(&1.field == "total_amount"))
      assert amount_change.type == "modified"
    end

    test "returns added lines with summary info" do
      old = %{"lines" => []}

      new = %{
        "lines" => [
          %{
            "line_ref" => "il_123",
            "line_number" => 1,
            "line_type" => "line_item",
            "description" => "Product A",
            "amount" => "100.00"
          }
        ]
      }

      detail = VersionDiff.compute_detail(old, new)

      assert length(detail.lines.added) == 1
      [added] = detail.lines.added
      assert added.line_ref == "il_123"
      assert added.description == "Product A"
    end

    test "returns modified line details with field changes" do
      old = %{
        "lines" => [
          %{"line_ref" => "il_123", "amount" => "100.00", "quantity" => "1"}
        ]
      }

      new = %{
        "lines" => [
          %{"line_ref" => "il_123", "amount" => "150.00", "quantity" => "2"}
        ]
      }

      detail = VersionDiff.compute_detail(old, new)

      assert length(detail.lines.modified) == 1
      [modified] = detail.lines.modified
      assert modified.line_ref == "il_123"

      amount_change = Enum.find(modified.changes, &(&1.field == "amount"))
      assert amount_change.from == "100.00"
      assert amount_change.to == "150.00"
    end
  end

  describe "line matching - Tier 1 (line_ref)" do
    test "matches lines by exact line_ref" do
      old = %{
        "lines" => [
          %{"line_ref" => "il_abc123", "amount" => "100.00"}
        ]
      }

      new = %{
        "lines" => [
          %{"line_ref" => "il_abc123", "amount" => "150.00"}
        ]
      }

      detail = VersionDiff.compute_detail(old, new)

      # Should be modified, not added+removed
      assert detail.lines.added == []
      assert detail.lines.removed == []
      assert length(detail.lines.modified) == 1
    end
  end

  describe "line matching - Tier 2 (signature)" do
    test "QuickBooks reordered lines don't show as add/remove" do
      # QuickBooks uses indexed refs that shift when a new line is inserted
      # Old: position 1 = PROD-A (ref "1"), position 2 = PROD-B (ref "2")
      old = %{
        "lines" => [
          %{
            "line_ref" => "1",
            "line_type" => "line_item",
            "sku" => "PROD-A",
            "amount" => "100.00",
            "description" => "Product A"
          },
          %{
            "line_ref" => "2",
            "line_type" => "line_item",
            "sku" => "PROD-B",
            "amount" => "200.00",
            "description" => "Product B"
          }
        ]
      }

      # New line inserted at position 1, existing lines shift down
      # Position 1 = NEW (ref "1"), position 2 = PROD-A (ref "2"), position 3 = PROD-B (ref "3")
      # PROD-A's ref changed from "1" to "2", PROD-B's ref changed from "2" to "3"
      new = %{
        "lines" => [
          %{
            "line_ref" => "1",
            "line_type" => "line_item",
            "sku" => "NEW-ITEM",
            "amount" => "50.00",
            "description" => "New Item"
          },
          %{
            "line_ref" => "2",
            "line_type" => "line_item",
            "sku" => "PROD-A",
            "amount" => "100.00",
            "description" => "Product A"
          },
          %{
            "line_ref" => "3",
            "line_type" => "line_item",
            "sku" => "PROD-B",
            "amount" => "200.00",
            "description" => "Product B"
          }
        ]
      }

      detail = VersionDiff.compute_detail(old, new)

      # PROD-A and PROD-B should match by signature (refs shifted)
      # Only NEW-ITEM should be added
      assert length(detail.lines.added) == 1
      [added] = detail.lines.added
      assert added.sku == "NEW-ITEM"

      # Nothing removed - existing lines found by signature
      assert detail.lines.removed == []

      # Nothing modified - content unchanged (only position/ref changed)
      assert detail.lines.modified == []
    end

    test "matches by signature when line_ref changes but content same" do
      old = %{
        "lines" => [
          %{
            "line_ref" => "old_ref_1",
            "line_type" => "line_item",
            "sku" => "SKU-123",
            "amount" => "99.99",
            "description" => "Widget"
          }
        ]
      }

      new = %{
        "lines" => [
          %{
            "line_ref" => "new_ref_1",
            "line_type" => "line_item",
            "sku" => "SKU-123",
            "amount" => "99.99",
            "description" => "Widget"
          }
        ]
      }

      detail = VersionDiff.compute_detail(old, new)

      # Should match by signature, not show as add/remove
      assert detail.lines.added == []
      assert detail.lines.removed == []
    end

    test "matches lines with nil line_ref by signature" do
      old = %{
        "lines" => [
          %{
            "line_type" => "line_item",
            "sku" => "ABC",
            "amount" => "50.00",
            "description" => "Test"
          }
        ]
      }

      new = %{
        "lines" => [
          %{
            "line_type" => "line_item",
            "sku" => "ABC",
            "amount" => "50.00",
            "description" => "Test"
          }
        ]
      }

      detail = VersionDiff.compute_detail(old, new)

      assert detail.lines.added == []
      assert detail.lines.removed == []
      assert detail.lines.modified == []
    end
  end

  describe "line matching - Tier 3 (position fallback)" do
    test "falls back to position when no ref or signature match" do
      old = %{
        "lines" => [
          %{"amount" => "100.00"}
        ]
      }

      new = %{
        "lines" => [
          %{"amount" => "150.00"}
        ]
      }

      detail = VersionDiff.compute_detail(old, new)

      # Should match by position
      assert detail.lines.added == []
      assert detail.lines.removed == []
      assert length(detail.lines.modified) == 1
    end
  end

  describe "decimal comparison" do
    test "treats string and Decimal as equal" do
      old = %{"total_amount" => "100.00", "lines" => []}
      new = %{"total_amount" => Decimal.new("100.00"), "lines" => []}

      summary = VersionDiff.compute_summary(old, new)

      # total_amount should NOT be in changed_fields
      refute "total_amount" in summary["changed_fields"]
    end

    test "treats equivalent decimals as equal regardless of format" do
      old = %{"total_amount" => "100", "lines" => []}
      new = %{"total_amount" => "100.00", "lines" => []}

      summary = VersionDiff.compute_summary(old, new)

      refute "total_amount" in summary["changed_fields"]
    end

    test "treats nil and empty string as equivalent" do
      old = %{"customer_id" => nil, "lines" => []}
      new = %{"customer_id" => "", "lines" => []}

      summary = VersionDiff.compute_summary(old, new)

      refute "customer_id" in summary["changed_fields"]
    end
  end

  describe "compute_signature/1" do
    test "normalizes SKU to lowercase" do
      line1 = %{
        "line_type" => "line_item",
        "sku" => "ABC-123",
        "amount" => "10",
        "description" => "Test"
      }

      line2 = %{
        "line_type" => "line_item",
        "sku" => "abc-123",
        "amount" => "10",
        "description" => "Test"
      }

      assert VersionDiff.compute_signature(line1) == VersionDiff.compute_signature(line2)
    end

    test "normalizes description to lowercase and trims" do
      line1 = %{
        "line_type" => "line_item",
        "sku" => "X",
        "amount" => "10",
        "description" => "  Test Item  "
      }

      line2 = %{
        "line_type" => "line_item",
        "sku" => "X",
        "amount" => "10",
        "description" => "test item"
      }

      assert VersionDiff.compute_signature(line1) == VersionDiff.compute_signature(line2)
    end

    test "normalizes amount as decimal string" do
      line1 = %{
        "line_type" => "line_item",
        "sku" => "X",
        "amount" => "100.00",
        "description" => ""
      }

      line2 = %{
        "line_type" => "line_item",
        "sku" => "X",
        "amount" => Decimal.new("100"),
        "description" => ""
      }

      assert VersionDiff.compute_signature(line1) == VersionDiff.compute_signature(line2)
    end

    test "handles nil values gracefully" do
      line = %{"line_type" => nil, "sku" => nil, "amount" => nil, "description" => nil}

      # Should not raise
      sig = VersionDiff.compute_signature(line)
      assert is_binary(sig)
    end
  end

  describe "edge cases" do
    test "handles empty lines arrays" do
      old = %{"lines" => []}
      new = %{"lines" => []}

      detail = VersionDiff.compute_detail(old, new)

      assert detail.lines.added == []
      assert detail.lines.removed == []
      assert detail.lines.modified == []
    end

    test "handles missing lines key" do
      old = %{"total_amount" => "100"}
      new = %{"total_amount" => "100"}

      detail = VersionDiff.compute_detail(old, new)

      assert detail.lines.added == []
      assert detail.lines.removed == []
    end

    test "handles nil payloads in compute_detail" do
      detail = VersionDiff.compute_detail(nil, nil)

      assert detail.fields == []
      assert detail.lines.added == []
    end

    test "handles initial version (nil old, valid new)" do
      new = %{
        "lines" => [%{"line_ref" => "1", "amount" => "100"}]
      }

      detail = VersionDiff.compute_detail(nil, new)

      assert length(detail.lines.added) == 1
      assert detail.lines.removed == []
    end
  end
end
