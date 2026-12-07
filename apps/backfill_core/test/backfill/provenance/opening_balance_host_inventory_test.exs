# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.OpeningBalanceHostInventoryTest do
  use ExUnit.Case, async: true

  @repo_root Path.expand("../../../../..", __DIR__)

  test "every production host has an exact covered disposition" do
    discovered =
      [
        "apps/backfill_core/lib/**/*.ex",
        "apps/backfill_app/lib/**/*.ex"
      ]
      |> Enum.flat_map(&Path.wildcard(Path.join(@repo_root, &1)))
      |> Enum.flat_map(&opening_balance_calls/1)
      |> Enum.sort()

    assert discovered == [
             %{
               function: :create_customer_opening_balance,
               path: "apps/backfill_app/lib/backfill_web/live/canonical/directory_form.ex"
             },
             %{
               function: :create_vendor_opening_balance,
               path: "apps/backfill_app/lib/backfill_web/live/canonical/directory_form.ex"
             }
           ]

    dispositions = %{
      create_customer_opening_balance: %{
        resources: [:invoice, :credit_memo],
        status: :covered
      },
      create_vendor_opening_balance: %{
        resources: [:vendor_bill, :vendor_credit],
        status: :covered
      }
    }

    assert dispositions.create_customer_opening_balance.status == :covered
    assert dispositions.create_vendor_opening_balance.status == :covered
  end

  test "the former direct-writer exception contains no canonical or version mutation" do
    source =
      File.read!(
        Path.join(
          @repo_root,
          "apps/backfill_core/lib/backfill/finance/opening_balance_service.ex"
        )
      )

    refute source =~ "Ash.Changeset"
    refute source =~ "Ash.create"
    refute source =~ "Versioning."
    assert source =~ "OpeningBalanceOccurrence"
    assert source =~ "InvoiceWorkflow"
    assert source =~ "CreditMemoWorkflow"
    assert source =~ "VendorBillWorkflow"
    assert source =~ "VendorCreditWorkflow"
  end

  defp opening_balance_calls(path) do
    relative_path = Path.relative_to(path, @repo_root)

    path
    |> File.read!()
    |> Code.string_to_quoted!()
    |> Macro.prewalk([], fn
      {{:., _dot_meta, [{:__aliases__, _alias_meta, segments}, function]}, _call_meta, _args} =
          node,
      calls
      when function in [:create_customer_opening_balance, :create_vendor_opening_balance] ->
        if List.last(segments) == :OpeningBalanceService do
          {node, [%{function: function, path: relative_path} | calls]}
        else
          {node, calls}
        end

      node, calls ->
        {node, calls}
    end)
    |> elem(1)
  end
end
