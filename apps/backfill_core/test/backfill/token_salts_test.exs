# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.TokenSaltsTest do
  use ExUnit.Case, async: false

  alias Backfill.TokenSalts

  @env_var "BACKFILL_TOKEN_SALT_INVOICE_PAYMENT"

  setup do
    original_env = System.get_env(@env_var)
    original_config = Application.get_env(:backfill_core, :token_salts)

    on_exit(fn ->
      restore_env(original_env)

      case original_config do
        nil -> Application.delete_env(:backfill_core, :token_salts)
        value -> Application.put_env(:backfill_core, :token_salts, value)
      end
    end)

    :ok
  end

  test "uses runtime environment salt when configured" do
    System.put_env(@env_var, "runtime-invoice-salt")
    Application.put_env(:backfill_core, :token_salts, %{invoice_payment: "config-salt"})

    assert TokenSalts.salt!(:invoice_payment) == "runtime-invoice-salt"
  end

  test "falls back to application config when env var is absent" do
    System.delete_env(@env_var)
    Application.put_env(:backfill_core, :token_salts, %{"invoice_payment" => "config-salt"})

    assert TokenSalts.salt!(:invoice_payment) == "config-salt"
  end

  test "keeps compatibility default when no override exists" do
    System.delete_env(@env_var)
    Application.delete_env(:backfill_core, :token_salts)

    assert TokenSalts.salt!(:invoice_payment) == "invoice_payment"
    assert TokenSalts.salt!(:invoice_form_command) == "invoice_form_command_v1"
    assert TokenSalts.salt!(:credit_memo_form_command) == "credit_memo_form_command_v1"
    assert TokenSalts.salt!(:journal_entry_form_command) == "journal_entry_form_command_v1"
  end

  defp restore_env(nil), do: System.delete_env(@env_var)
  defp restore_env(value), do: System.put_env(@env_var, value)
end
