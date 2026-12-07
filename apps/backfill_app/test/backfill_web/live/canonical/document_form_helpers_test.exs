# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Live.Canonical.DocumentFormHelpersTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.Live.Canonical.DocumentFormHelpers

  test "each editor accepts its own recovery token and rejects tokens from the other editors" do
    salts =
      ~w(bill_payment_form_command credit_memo_form_command deposit_form_command invoice_form_command payment_form_command refund_receipt_form_command sales_receipt_form_command vendor_bill_form_command vendor_credit_form_command)a

    tenant = %{id: Ecto.UUID.generate()}
    id = Ecto.UUID.generate()
    key = Ecto.UUID.generate()
    actor = Backfill.Actor.new(%{id: Ecto.UUID.generate()}, tenant, %{role: :member})

    socket =
      Phoenix.Component.assign(%Phoenix.LiveView.Socket{assigns: %{__changed__: %{}, flash: %{}}},
        live_action: :edit,
        tenant: tenant,
        selected_id: id,
        actor: actor
      )

    for issuer <- salts do
      token = DocumentFormHelpers.sign_form_command(socket.assigns, tenant.id, id, key, issuer)

      for receiver <- salts do
        params = %{"_#{receiver}" => token}

        result =
          DocumentFormHelpers.recover_form(socket, params, receiver, fn _, _ -> :validated end)

        if receiver == issuer do
          assert result == :validated
        else
          assert {:noreply, rejected} = result
          assert Phoenix.Flash.get(rejected.assigns.flash, :error) =~ "could not be recovered"
        end
      end
    end
  end

  defp item(attrs) do
    Map.merge(%{id: "item-1", name: "Pro plan", description: nil, unit_price: nil}, attrs)
  end

  describe "currency_options/2" do
    test "uses the tenant capability when a full LiveView assign map is available" do
      assigns = %{
        selected_tenant: %{functional_currency: "CAD", currency_capability: :single_currency}
      }

      assert DocumentFormHelpers.currency_options(assigns, nil) == [{"CAD", "CAD"}]
    end

    test "retains only the current value for an isolated form component" do
      assert DocumentFormHelpers.currency_options(%{}, "usd") == [{"USD", "USD"}]
      assert DocumentFormHelpers.currency_options(%{}, nil) == []
    end

    test "retains an unsupported historical value without relabeling it" do
      assigns = %{
        selected_tenant: %{functional_currency: "CAD", currency_capability: :single_currency}
      }

      assert DocumentFormHelpers.currency_options(assigns, "legacy") == [
               {"CAD", "CAD"},
               {"LEGACY (historical)", "LEGACY"}
             ]
    end
  end

  describe "apply_item_to_line/3" do
    test "prefills rate from item unit_price when rate is blank" do
      line = %{"item_id" => nil, "description" => "", "rate" => ""}

      result =
        DocumentFormHelpers.apply_item_to_line(line, item(%{unit_price: Decimal.new("42.50")}))

      assert result["item_id"] == "item-1"
      assert result["rate"] == "42.50"
    end

    test "preserves user-typed rate by default (overwrite_rate: false)" do
      line = %{"rate" => "99.99"}

      result =
        DocumentFormHelpers.apply_item_to_line(line, item(%{unit_price: Decimal.new("42.50")}))

      assert result["rate"] == "99.99"
    end

    test "overwrites existing rate when overwrite_rate: true" do
      line = %{"rate" => "99.99"}

      result =
        DocumentFormHelpers.apply_item_to_line(
          line,
          item(%{unit_price: Decimal.new("42.50")}),
          overwrite_rate: true
        )

      assert result["rate"] == "42.50"
    end

    test "leaves rate untouched when item unit_price is nil" do
      line = %{"rate" => "10.00"}
      result = DocumentFormHelpers.apply_item_to_line(line, item(%{unit_price: nil}))

      assert result["rate"] == "10.00"
    end

    test "does not add rate key when unit_price is nil and line has no rate" do
      line = %{"item_id" => nil}
      result = DocumentFormHelpers.apply_item_to_line(line, item(%{unit_price: nil}))

      refute Map.has_key?(result, "rate")
      assert result["item_id"] == "item-1"
    end

    test "treats whitespace-only rate as blank and prefills" do
      line = %{"rate" => "   "}
      result = DocumentFormHelpers.apply_item_to_line(line, item(%{unit_price: Decimal.new("5")}))

      assert result["rate"] == "5"
    end

    test "sets description from item.description when present, falling back to item.name" do
      line = %{"description" => ""}

      desc_result =
        DocumentFormHelpers.apply_item_to_line(line, item(%{description: "Detailed copy"}))

      name_result = DocumentFormHelpers.apply_item_to_line(line, item(%{description: nil}))

      assert desc_result["description"] == "Detailed copy"
      assert name_result["description"] == "Pro plan"
    end

    test "preserves user-typed description when overwrite_description: false" do
      line = %{"description" => "custom copy"}

      result =
        DocumentFormHelpers.apply_item_to_line(
          line,
          item(%{description: "item copy"}),
          overwrite_description: false
        )

      assert result["description"] == "custom copy"
    end
  end
end
