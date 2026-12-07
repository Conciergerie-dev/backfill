# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Extensions.PaymentLinks.SchemaTest do
  use ExUnit.Case, async: true

  alias Backfill.Extensions.PaymentLinks.Schema

  defp valid_attrs do
    %{
      token: "test-token-123",
      url: "https://pay.example.com/link/abc",
      status: "active"
    }
  end

  describe "new/1" do
    test "creates schema with valid attributes" do
      assert {:ok, schema} = Schema.new(valid_attrs())
      assert schema.token == "test-token-123"
      assert schema.url == "https://pay.example.com/link/abc"
      assert schema.status == "active"
      assert schema.link_type == "backfill"
    end

    test "defaults status to active" do
      attrs = Map.delete(valid_attrs(), :status)
      assert {:ok, schema} = Schema.new(attrs)
      assert schema.status == "active"
    end

    test "defaults link_type to backfill" do
      assert {:ok, schema} = Schema.new(valid_attrs())
      assert schema.link_type == "backfill"
    end

    test "sets created_at" do
      assert {:ok, schema} = Schema.new(valid_attrs())
      assert %DateTime{} = schema.created_at
    end

    test "returns error when url is missing" do
      attrs = Map.delete(valid_attrs(), :url)
      assert {:error, {:missing_required_field, :url}} = Schema.new(attrs)
    end

    test "returns error when token is missing for backfill links" do
      attrs = Map.delete(valid_attrs(), :token)
      assert {:error, {:missing_required_field, :token}} = Schema.new(attrs)
    end

    test "allows nil token for stripe_hosted links" do
      attrs = valid_attrs() |> Map.put(:link_type, "stripe_hosted") |> Map.delete(:token)
      assert {:ok, schema} = Schema.new(attrs)
      assert schema.token == nil
      assert schema.link_type == "stripe_hosted"
    end

    test "returns error for invalid status" do
      attrs = Map.put(valid_attrs(), :status, "invalid")
      assert {:error, {:invalid_status, "invalid", _}} = Schema.new(attrs)
    end

    test "accepts all valid statuses" do
      for status <- ~w(active paid expired cancelled) do
        attrs = Map.put(valid_attrs(), :status, status)
        assert {:ok, schema} = Schema.new(attrs)
        assert schema.status == status
      end
    end

    test "parses expires_at from ISO8601 string" do
      attrs = Map.put(valid_attrs(), :expires_at, "2026-12-31T23:59:59Z")
      assert {:ok, schema} = Schema.new(attrs)
      assert %DateTime{} = schema.expires_at
    end

    test "accepts DateTime for expires_at" do
      dt = DateTime.utc_now()
      attrs = Map.put(valid_attrs(), :expires_at, dt)
      assert {:ok, schema} = Schema.new(attrs)
      assert schema.expires_at == dt
    end

    test "normalizes string keys to atom keys" do
      attrs = %{"token" => "tok", "url" => "https://example.com", "status" => "active"}
      assert {:ok, schema} = Schema.new(attrs)
      assert schema.token == "tok"
      assert schema.url == "https://example.com"
    end

    test "includes optional Stripe fields" do
      attrs =
        valid_attrs()
        |> Map.merge(%{
          stripe_payment_intent_id: "pi_123",
          stripe_checkout_session_id: "cs_456",
          amount_received: 5000,
          currency: "usd"
        })

      assert {:ok, schema} = Schema.new(attrs)
      assert schema.stripe_payment_intent_id == "pi_123"
      assert schema.stripe_checkout_session_id == "cs_456"
      assert schema.amount_received == 5000
      assert schema.currency == "usd"
    end
  end

  describe "new!/1" do
    test "returns schema for valid attrs" do
      schema = Schema.new!(valid_attrs())
      assert schema.url == "https://pay.example.com/link/abc"
    end

    test "raises for invalid attrs" do
      assert_raise ArgumentError, fn ->
        Schema.new!(%{})
      end
    end
  end

  describe "to_map/1" do
    test "converts schema to string-keyed map" do
      {:ok, schema} = Schema.new(valid_attrs())
      map = Schema.to_map(schema)

      assert map["token"] == "test-token-123"
      assert map["url"] == "https://pay.example.com/link/abc"
      assert map["status"] == "active"
      assert map["link_type"] == "backfill"
    end

    test "strips nil values" do
      {:ok, schema} = Schema.new(valid_attrs())
      map = Schema.to_map(schema)

      refute Map.has_key?(map, "stripe_payment_intent_id")
      refute Map.has_key?(map, "amount_received")
    end

    test "converts DateTime to ISO8601" do
      dt = DateTime.new!(~D[2026-01-15], ~T[10:30:00], "Etc/UTC")
      attrs = Map.put(valid_attrs(), :expires_at, dt)
      {:ok, schema} = Schema.new(attrs)
      map = Schema.to_map(schema)

      assert map["expires_at"] == "2026-01-15T10:30:00Z"
    end
  end

  describe "mark_paid/2" do
    test "sets status to paid and paid_at" do
      {:ok, schema} = Schema.new(valid_attrs())
      paid = Schema.mark_paid(schema)

      assert paid.status == "paid"
      assert %DateTime{} = paid.paid_at
    end

    test "accepts payment details" do
      {:ok, schema} = Schema.new(valid_attrs())

      paid =
        Schema.mark_paid(schema, %{
          stripe_payment_intent_id: "pi_123",
          amount_received: 5000,
          currency: "usd"
        })

      assert paid.stripe_payment_intent_id == "pi_123"
      assert paid.amount_received == 5000
      assert paid.currency == "usd"
    end
  end

  describe "mark_expired/1" do
    test "sets status to expired" do
      {:ok, schema} = Schema.new(valid_attrs())
      expired = Schema.mark_expired(schema)
      assert expired.status == "expired"
    end
  end

  describe "mark_cancelled/1" do
    test "sets status to cancelled" do
      {:ok, schema} = Schema.new(valid_attrs())
      cancelled = Schema.mark_cancelled(schema)
      assert cancelled.status == "cancelled"
    end
  end

  describe "active?/1" do
    test "returns true for active status" do
      {:ok, schema} = Schema.new(valid_attrs())
      assert Schema.active?(schema) == true
    end

    test "returns false for non-active status" do
      {:ok, schema} = Schema.new(Map.put(valid_attrs(), :status, "paid"))
      assert Schema.active?(schema) == false
    end
  end

  describe "paid?/1" do
    test "returns true for paid status" do
      {:ok, schema} = Schema.new(Map.put(valid_attrs(), :status, "paid"))
      assert Schema.paid?(schema) == true
    end

    test "returns false for non-paid status" do
      {:ok, schema} = Schema.new(valid_attrs())
      assert Schema.paid?(schema) == false
    end
  end

  describe "stripe_hosted?/1" do
    test "returns true for stripe_hosted link_type" do
      attrs = valid_attrs() |> Map.put(:link_type, "stripe_hosted")
      {:ok, schema} = Schema.new(attrs)
      assert Schema.stripe_hosted?(schema) == true
    end

    test "returns false for backfill link_type" do
      {:ok, schema} = Schema.new(valid_attrs())
      assert Schema.stripe_hosted?(schema) == false
    end
  end

  describe "valid_statuses/0" do
    test "returns list of valid status strings" do
      statuses = Schema.valid_statuses()
      assert is_list(statuses)
      assert "active" in statuses
      assert "paid" in statuses
      assert "expired" in statuses
      assert "cancelled" in statuses
    end
  end
end
