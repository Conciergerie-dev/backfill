# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.VendorBillAutoPost do
  @moduledoc """
  Fork: single owner for checking posting prerequisites and automatically posting a draft or
  pending-approval `VendorBill` before applying a bank `BillPayment`.
  """

  import Ecto.Query

  alias Backfill.Actor
  alias Backfill.ApprovalSettings
  alias Backfill.Domains.Procurement
  alias Backfill.Inbound.Finance.VendorBillWorkflow
  alias Backfill.Inbox.DocumentApproval.QontoMatch
  alias Backfill.Ledger.PeriodLock
  alias Backfill.Money.Currency
  alias Backfill.Permissions
  alias Backfill.Platform.ConnectionDefaults
  alias Backfill.Policies.Config
  alias Backfill.Provenance.BankTransactionMutationCompanion
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalVersion, Tenant}
  alias Backfill.Resources.Finance.{Account, BankAccount, BankTransaction, VendorBill}
  alias Backfill.Vat.{Accounts, Deduction}

  @doc "Validates all posting prerequisites before creating and auto-posting a new VendorBill."
  @spec preflight_for_new_bill(map(), [map()], term(), String.t() | nil, keyword()) ::
          :ok | {:error, term()}
  def preflight_for_new_bill(tenant, lines, tax_amount, currency, opts \\ []) do
    tenant = fresh_tenant(tenant)

    vat_ctx = %{
      tax_amount: tax_amount,
      total_amount: Keyword.get(opts, :total_amount),
      vat_allocation: Keyword.get(opts, :vat_allocation)
    }

    with :ok <- check_approval_mode(tenant),
         :ok <- check_period_open(tenant, Keyword.get(opts, :bill_date)),
         :ok <- check_functional_currency(tenant, currency),
         {:ok, required_slots} <- required_slots(tenant, lines, vat_ctx) do
      check_slots_for_preflight(tenant.id, required_slots)
    end
  end

  @doc "Validates that an existing VendorBill can be settled (and auto-posted if still draft)."
  @spec preflight_existing_bill(map(), VendorBill.t(), String.t() | nil, Decimal.t(), keyword()) ::
          :ok | {:error, term()}
  def preflight_existing_bill(
        tenant,
        %VendorBill{} = bill,
        txn_currency,
        txn_abs_amount,
        opts \\ []
      ) do
    tenant = fresh_tenant(tenant)

    with :ok <- check_bill_payable_status(bill),
         :ok <- check_bill_vendor(tenant.id, bill),
         :ok <- check_bill_currency(tenant, bill, txn_currency),
         :ok <- check_bill_remaining(bill, txn_abs_amount) do
      preflight_unposted_bill(tenant, bill, opts)
    end
  end

  @doc """
  Validates bank transaction, bank account, API connection, and bill readiness before
  auto-posting a linked draft/pending-approval VendorBill for settlement.
  """
  @spec preflight_bank_settlement(
          map(),
          VendorBill.t(),
          BankTransaction.t(),
          Decimal.t(),
          keyword()
        ) :: :ok | {:error, term()}
  def preflight_bank_settlement(
        tenant,
        %VendorBill{} = bill,
        %BankTransaction{} = transaction,
        txn_abs_amount,
        opts \\ []
      ) do
    tenant = fresh_tenant(tenant)

    with :ok <- maybe_authorize_actor(opts, tenant.id),
         {:ok, fresh_txn} <- load_bank_transaction(transaction.id, tenant.id),
         {:ok, fresh_bill} <- load_bill(bill.id, tenant.id),
         :ok <- check_transaction_pending(fresh_txn),
         :ok <- check_transaction_head_unchanged(transaction, fresh_txn),
         {:ok, allocated} <- check_outflow_and_exact_amount(fresh_txn, txn_abs_amount),
         :ok <- check_period_open(tenant, fresh_txn.posted_at),
         :ok <- check_bank_account_ready(tenant.id, fresh_txn),
         {:ok, _conn_id} <- ConnectionDefaults.api_connection_id(tenant) do
      preflight_existing_bill(tenant, fresh_bill, fresh_txn.currency, allocated, opts)
    end
  end

  # Preflight stays side-effect free: 44566 is only provisioned in auto_post_bill/6 once the full
  # transaction (or batch) passes preflight, while conflicts on 44566 are rejected up front.
  defp preflight_unposted_bill(tenant, %VendorBill{approval_status: status} = bill, _opts)
       when status in [:draft, :pending_approval] do
    lines = latest_lines(tenant.id, bill.id)
    vat_ctx = bill_vat_context(bill)

    with :ok <- check_approval_mode(tenant),
         :ok <- check_period_open(tenant, bill_entry_date(bill)),
         {:ok, required_slots} <- required_slots(tenant, lines, vat_ctx) do
      check_slots_for_preflight(tenant.id, required_slots)
    end
  end

  defp preflight_unposted_bill(_tenant, _bill, _opts), do: :ok

  @doc """
  Ensures `bill_or_id` is in `:approved` status before settlement.

  If the bill is `:draft` or `:pending_approval`, creates account `44566` if needed, runs
  all readiness checks before mutating anything, and posts it through `VendorBillWorkflow`.
  """
  @spec ensure_posted(VendorBill.t() | Ecto.UUID.t(), map(), keyword()) ::
          {:ok, VendorBill.t()} | {:error, term()}
  def ensure_posted(bill_or_id, tenant, opts) when is_list(opts) do
    actor = Keyword.get(opts, :actor)
    surface = Keyword.get(opts, :surface, :ui)
    tenant = fresh_tenant(tenant)

    with :ok <- authorize_actor(actor, tenant.id),
         {:ok, %VendorBill{} = bill} <- load_bill(bill_or_id, tenant.id),
         :ok <- check_bill_payable_status(bill) do
      case bill.approval_status do
        :approved ->
          {:ok, bill}

        status when status in [:draft, :pending_approval] ->
          auto_post_bill(bill, status, tenant, actor, surface, opts)
      end
    end
  end

  @doc "Human-readable error message for UI flashes and API responses."
  @spec error_message(term()) :: String.t()
  def error_message(:vat_deduction_unset),
    do: "Choose whether this company deducts VAT in Settings > Accounting before posting."

  def error_message(:vendor_bill_approval_required),
    do: "Cannot auto-post this supplier bill because bills require approval first."

  def error_message(:vendor_bill_void),
    do: "Cannot post payment: the linked supplier bill is void."

  def error_message(:vendor_bill_rejected),
    do: "Cannot post payment: the linked supplier bill was rejected."

  def error_message(:vendor_bill_already_paid),
    do: "Cannot post payment: the linked supplier bill is already paid."

  def error_message(:bank_transaction_selected_target_missing),
    do: "Cannot post payment: the linked supplier bill could not be found."

  def error_message(:bill_payment_allocation_exceeds_vendor_bill_balance),
    do: "Cannot post payment: transaction amount exceeds the bill's remaining balance."

  def error_message(:bill_payment_allocation_valuation_unsupported),
    do: "Cannot post payment: foreign-currency bill settlement is not supported automatically."

  def error_message(:bank_transaction_selected_target_currency_mismatch),
    do: "Cannot post payment: bank transaction currency does not match the linked supplier bill."

  def error_message(:bank_account_gl_account_id_required),
    do: "Cannot post payment: the bank account has no linked GL account."

  def error_message(:bank_transaction_account_dependency_inactive),
    do: "Cannot post payment: the linked bank GL account is inactive."

  def error_message(:bank_transaction_account_dependency_missing),
    do: "Cannot post payment: the linked bank GL account could not be found."

  def error_message(:forbidden),
    do: "You do not have permission to post supplier bills or bank transactions."

  def error_message(:bank_transaction_bank_account_inactive),
    do: "Cannot post payment: the bank account is inactive."

  def error_message(:bank_transaction_bank_account_currency_mismatch),
    do: "Cannot post payment: transaction currency does not match the bank account currency."

  def error_message(:api_connection_required),
    do: "Cannot post payment: workspace API connection is not configured."

  def error_message(:duplicate_matched_vendor_bill),
    do: "Cannot post batch: multiple selected transactions target the same supplier bill."

  def error_message(:bank_transaction_not_pending),
    do: "Cannot post payment: the bank transaction is no longer pending."

  def error_message(:bank_transaction_not_found),
    do: "Cannot post payment: the bank transaction could not be found."

  def error_message(:bank_transaction_dependency_changed),
    do:
      "Cannot post payment: the bank transaction changed since it was loaded. Refresh and try again."

  def error_message(:bank_posting_attempt_missing),
    do: "Cannot unpost payment: bank posting attempt metadata is missing."

  def error_message(:bank_unpost_target_head_changed),
    do: "Cannot unpost payment: the linked expense was modified after posting."

  def error_message({:invalid_payload, _errors}),
    do: "Cannot post: the supplier bill dates or amounts are invalid."

  def error_message(:bank_transaction_vendor_mismatch),
    do: "Cannot post payment: bank transaction vendor does not match the linked supplier bill."

  def error_message(:bill_payment_vendor_dependency_missing),
    do: "Cannot post payment: the linked supplier bill's vendor could not be found."

  def error_message(:bill_payment_vendor_dependency_ambiguous),
    do: "Cannot post payment: the linked supplier bill's vendor is ambiguous."

  def error_message(:bill_payment_vendor_id_required),
    do: "Cannot post payment: the linked supplier bill has no vendor."

  def error_message(:bank_transaction_direction_invalid),
    do: "Cannot post payment: bank transaction must be an outflow."

  def error_message(:bank_transaction_application_amount_invalid),
    do: "Cannot post payment: allocation amount must be positive."

  def error_message(:bank_transaction_application_amount_mismatch),
    do: "Cannot post payment: allocation amount must equal the full bank transaction amount."

  def error_message({:period_closed, %Date{} = date}) do
    "Cannot post: accounting period for #{Date.to_iso8601(date)} is closed."
  end

  def error_message(:period_closed),
    do: "Cannot post: the accounting period is closed."

  def error_message({:missing_posting_slots, slots}) do
    slot_names = Enum.map_join(slots, ", ", &"'#{&1}'")

    "Cannot post: missing account for #{slot_names}. Assign accounts in Settings > Accounting."
  end

  def error_message({:vendor_bill_post_command_terminal, _status, reason}),
    do: error_message(reason)

  def error_message(reason), do: "Posting failed: #{inspect(reason)}"

  defp auto_post_bill(bill, status, tenant, actor, surface, opts) do
    lines = latest_lines(tenant.id, bill.id)
    vat_ctx = bill_vat_context(bill)

    with :ok <- check_approval_mode(tenant),
         :ok <- check_period_open(tenant, bill_entry_date(bill)),
         {:ok, required} <- required_slots(tenant, lines, vat_ctx) do
      # Create 44566 outside any transaction before running slot readiness checks.
      maybe_ensure_recoverable_account(tenant.id, required)
      process_auto_post_bill(bill, status, tenant, required, actor, surface, opts)
    end
  end

  defp process_auto_post_bill(bill, status, tenant, required, actor, surface, opts) do
    with :ok <- check_slots(tenant.id, required) do
      action = if status == :draft, do: :post, else: :approve
      command_key = auto_post_command_key(opts, bill.id, action)

      executor_id =
        Keyword.get(opts, :executor_id, "Backfill.Finance.VendorBillAutoPost/#{action}")

      VendorBillWorkflow.process(
        tenant,
        bill,
        actor: actor,
        actor_provenance: [
          surface: surface,
          action: action,
          target_document_id: bill.id,
          idempotency_key: command_key,
          idempotency_scope: "vendor_bill:#{surface}:auto_post",
          executor_id: executor_id
        ],
        quarantine?: false,
        reactor_async?: false,
        workflow_tracking?: false
      )
    end
  end

  defp auto_post_command_key(opts, bill_id, action) do
    case Keyword.get(opts, :idempotency_key) do
      key when is_binary(key) and key != "" -> "#{key}:#{action}"
      _missing -> "auto-post:#{bill_id}:#{action}"
    end
  end

  defp load_bank_transaction(txn_id, tenant_id) when is_binary(txn_id) do
    case Ash.get(BankTransaction, txn_id,
           tenant: tenant_id,
           authorize?: false,
           not_found_error?: false
         ) do
      {:ok, %BankTransaction{tenant_id: ^tenant_id} = txn} -> {:ok, txn}
      {:ok, %BankTransaction{}} -> {:error, :tenant_mismatch}
      {:ok, nil} -> {:error, :bank_transaction_not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  defp load_bank_transaction(_other, _tenant_id), do: {:error, :bank_transaction_not_found}

  defp load_bill(%VendorBill{} = bill, tenant_id) do
    load_bill(bill.id, tenant_id)
  end

  defp load_bill(bill_id, tenant_id) when is_binary(bill_id) do
    case Procurement.get_canonical_vendor_bill(bill_id,
           tenant: tenant_id,
           authorize?: false,
           not_found_error?: false
         ) do
      {:ok, %VendorBill{} = bill} -> {:ok, bill}
      {:ok, nil} -> {:error, :bank_transaction_selected_target_missing}
      {:error, reason} -> {:error, reason}
    end
  end

  defp load_bill(_other, _tenant_id), do: {:error, :bank_transaction_selected_target_missing}

  defp check_bill_payable_status(%VendorBill{approval_status: :void}),
    do: {:error, :vendor_bill_void}

  defp check_bill_payable_status(%VendorBill{approval_status: :rejected}),
    do: {:error, :vendor_bill_rejected}

  defp check_bill_payable_status(%VendorBill{payment_status: :paid}),
    do: {:error, :vendor_bill_already_paid}

  defp check_bill_payable_status(%VendorBill{amount_remaining: %Decimal{} = remaining}) do
    if Decimal.compare(remaining, 0) == :gt,
      do: :ok,
      else: {:error, :vendor_bill_already_paid}
  end

  defp check_bill_payable_status(%VendorBill{}), do: :ok

  defp check_bill_currency(tenant, bill, txn_currency) do
    with {:ok, bill_cur} <- Currency.normalize_code(bill.currency),
         {:ok, txn_cur} <- Currency.normalize_code(txn_currency),
         true <- bill_cur == txn_cur do
      check_functional_currency(tenant, txn_currency)
    else
      _mismatch -> {:error, :bank_transaction_selected_target_currency_mismatch}
    end
  end

  defp check_functional_currency(tenant, currency) do
    with {:ok, cur} <- Currency.normalize_code(currency),
         {:ok, func} <- Currency.normalize_code(tenant.functional_currency),
         true <- cur == func do
      :ok
    else
      _mismatch -> {:error, :bill_payment_allocation_valuation_unsupported}
    end
  end

  defp check_bill_remaining(bill, txn_abs_amount) do
    remaining = bill.amount_remaining || bill.total_amount

    if is_struct(remaining, Decimal) and Decimal.compare(txn_abs_amount, remaining) in [:lt, :eq],
      do: :ok,
      else: {:error, :bill_payment_allocation_exceeds_vendor_bill_balance}
  end

  defp check_approval_mode(tenant) do
    if ApprovalSettings.requires_approval?(tenant, "finance.vendor_bill"),
      do: {:error, :vendor_bill_approval_required},
      else: :ok
  end

  defp check_transaction_pending(%BankTransaction{status: :pending}), do: :ok
  defp check_transaction_pending(_txn), do: {:error, :bank_transaction_not_pending}

  defp check_transaction_head_unchanged(caller_txn, fresh_txn) do
    if BankTransactionMutationCompanion.bank_head(caller_txn) ==
         BankTransactionMutationCompanion.bank_head(fresh_txn) do
      :ok
    else
      {:error, :bank_transaction_dependency_changed}
    end
  end

  @doc "Validates that the accounting period for `date` is open for `tenant`."
  @spec check_period_open(map(), Date.t() | DateTime.t() | String.t() | nil) ::
          :ok | {:error, {:period_closed, Date.t()}}
  def check_period_open(_tenant, nil), do: :ok

  def check_period_open(tenant, date_input) do
    case normalize_date(date_input) do
      %Date{} = date ->
        if PeriodLock.locked?(fresh_tenant(tenant), date),
          do: {:error, {:period_closed, date}},
          else: :ok

      nil ->
        :ok
    end
  end

  defp check_outflow_and_exact_amount(%BankTransaction{amount: txn_amount}, allocated_amount) do
    with true <-
           (is_struct(txn_amount, Decimal) and Decimal.negative?(txn_amount)) ||
             {:error, :bank_transaction_direction_invalid},
         {:ok, allocated} <- cast_positive_decimal(allocated_amount),
         true <-
           Decimal.equal?(allocated, Decimal.abs(txn_amount)) ||
             {:error, :bank_transaction_application_amount_mismatch} do
      {:ok, allocated}
    end
  end

  defp cast_positive_decimal(value) when not is_nil(value) do
    case Decimal.cast(value) do
      {:ok, dec} ->
        if Decimal.positive?(dec),
          do: {:ok, dec},
          else: {:error, :bank_transaction_application_amount_invalid}

      :error ->
        {:error, :bank_transaction_application_amount_invalid}
    end
  end

  defp cast_positive_decimal(_value), do: {:error, :bank_transaction_application_amount_invalid}

  defp normalize_date(%Date{} = date), do: date
  defp normalize_date(%DateTime{} = dt), do: DateTime.to_date(dt)
  defp normalize_date(%NaiveDateTime{} = dt), do: NaiveDateTime.to_date(dt)

  defp normalize_date(str) when is_binary(str) do
    case Date.from_iso8601(str) do
      {:ok, date} -> date
      _other -> nil
    end
  end

  defp normalize_date(_other), do: nil

  defp bill_entry_date(%VendorBill{} = bill),
    do: bill.document_date || bill.bill_date || bill.effective_date

  @doc "Verifies that `actor` is an authenticated actor in `tenant_id` with finance read/write access."
  @spec authorize_actor(term(), Ecto.UUID.t()) :: :ok | {:error, :forbidden}
  def authorize_actor(%Actor{} = actor, tenant_id) when is_binary(tenant_id) do
    if Actor.tenant_id(actor) == tenant_id and identified_actor?(actor) and
         permitted_finance_actor?(actor, tenant_id) do
      :ok
    else
      {:error, :forbidden}
    end
  end

  def authorize_actor(_other, _tenant_id), do: {:error, :forbidden}

  defp identified_actor?(actor) do
    non_empty_binary?(Actor.user_id(actor)) or non_empty_binary?(actor.api_client_id)
  end

  defp permitted_finance_actor?(%Actor{is_system_admin: true}, _tenant_id), do: true

  defp permitted_finance_actor?(actor, tenant_id) do
    Permissions.permitted_in_tenant?(actor, tenant_id, "finance:write") and
      Permissions.permitted_in_tenant?(actor, tenant_id, "finance:read")
  end

  defp non_empty_binary?(value), do: is_binary(value) and value != ""

  defp maybe_authorize_actor(opts, tenant_id) do
    if Keyword.has_key?(opts, :actor),
      do: authorize_actor(Keyword.get(opts, :actor), tenant_id),
      else: :ok
  end

  defp check_bill_vendor(_tenant_id, %VendorBill{vendor_id: vendor_id})
       when vendor_id in [nil, ""],
       do: {:error, :bill_payment_vendor_id_required}

  defp check_bill_vendor(tenant_id, %VendorBill{} = bill) do
    case QontoMatch.lookup_vendor_uuid(tenant_id, bill.vendor_id,
           source_system: bill.source_system,
           connection_id: bill.connection_id
         ) do
      {:ok, _uuid} -> :ok
      {:error, :ambiguous} -> {:error, :bill_payment_vendor_dependency_ambiguous}
      {:error, :missing} -> {:error, :bill_payment_vendor_dependency_missing}
    end
  end

  @doc "Validates that the bank transaction's bank account is active, GL-linked, and matches currency."
  @spec check_bank_account_ready(Ecto.UUID.t(), BankTransaction.t()) :: :ok | {:error, term()}
  def check_bank_account_ready(
        tenant_id,
        %BankTransaction{bank_account_id: bank_account_id} = txn
      )
      when is_binary(bank_account_id) do
    case Ash.get(BankAccount, bank_account_id,
           tenant: tenant_id,
           authorize?: false,
           not_found_error?: false
         ) do
      {:ok, %BankAccount{tenant_id: ^tenant_id, gl_account_id: gl_id} = account}
      when is_binary(gl_id) ->
        verify_bank_account_ready(tenant_id, account, gl_id, txn.currency)

      {:ok, _account} ->
        {:error, :bank_account_gl_account_id_required}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def check_bank_account_ready(_tenant_id, %BankTransaction{}),
    do: {:error, :bank_account_gl_account_id_required}

  defp verify_bank_account_ready(tenant_id, account, gl_id, txn_currency) do
    case verify_bank_account_status_and_currency(account, txn_currency) do
      :ok -> verify_gl_account_active(tenant_id, gl_id)
      {:error, _reason} = error -> error
    end
  end

  defp verify_gl_account_active(tenant_id, gl_account_id) do
    case Ash.get(Account, gl_account_id,
           tenant: tenant_id,
           authorize?: false,
           not_found_error?: false
         ) do
      {:ok, %Account{tenant_id: ^tenant_id, active: true}} ->
        :ok

      {:ok, %Account{tenant_id: ^tenant_id}} ->
        {:error, :bank_transaction_account_dependency_inactive}

      {:ok, _missing} ->
        {:error, :bank_transaction_account_dependency_missing}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp verify_bank_account_status_and_currency(%BankAccount{status: status}, _txn_currency)
       when status != :active,
       do: {:error, :bank_transaction_bank_account_inactive}

  defp verify_bank_account_status_and_currency(%BankAccount{currency: acc_cur}, txn_cur) do
    with {:ok, a} <- Currency.normalize_code(acc_cur),
         {:ok, t} <- Currency.normalize_code(txn_cur),
         true <- a == t do
      :ok
    else
      _mismatch -> {:error, :bank_transaction_bank_account_currency_mismatch}
    end
  end

  defp required_slots(tenant, lines, vat_ctx) do
    # VendorBillPack requires "ap" (and "expense" only when a charge line lacks an explicit account);
    # BillPaymentPack requires "ap" and "cash".
    base = base_slots(lines)

    if Deduction.carries_vat?(lines, vat_ctx.tax_amount, vat_ctx.total_amount) do
      vat_required_slots(tenant, base, vat_ctx.vat_allocation)
    else
      {:ok, base}
    end
  end

  defp vat_required_slots(tenant, base, vat_allocation) do
    case Deduction.rate(Deduction.setting(tenant.vat_settings), vat_allocation) do
      {:error, :vat_deduction_unset} ->
        {:error, :vat_deduction_unset}

      {:ok, rate} ->
        if Decimal.compare(rate, 0) == :gt,
          do: {:ok, base ++ ["tax_recoverable"]},
          else: {:ok, base}
    end
  end

  defp base_slots(lines) do
    if Deduction.needs_default_expense_slot?(lines),
      do: ["expense", "ap", "cash"],
      else: ["ap", "cash"]
  end

  defp maybe_ensure_recoverable_account(tenant_id, required_slots) do
    if "tax_recoverable" in required_slots do
      _ = Accounts.ensure(tenant_id, "tax_recoverable", Actor.system())
    end

    :ok
  end

  defp bill_vat_context(%VendorBill{} = bill) do
    %{
      tax_amount: bill.tax_amount,
      total_amount: bill.total_amount,
      vat_allocation: get_in(bill.metadata || %{}, ["vat_allocation"])
    }
  end

  defp check_slots_for_preflight(tenant_id, required) do
    account_map = Config.account_map_for_tenant(tenant_id)

    missing =
      Enum.filter(required, fn slot ->
        not slot_ready_for_preflight?(tenant_id, account_map, slot)
      end)

    if missing == [], do: :ok, else: {:error, {:missing_posting_slots, missing}}
  end

  defp slot_ready_for_preflight?(tenant_id, account_map, "tax_recoverable") do
    slot_assigned?(account_map, "tax_recoverable") or
      Accounts.provisionable?(tenant_id, "tax_recoverable")
  end

  defp slot_ready_for_preflight?(_tenant_id, account_map, slot),
    do: slot_assigned?(account_map, slot)

  defp check_slots(tenant_id, required) do
    account_map = Config.account_map_for_tenant(tenant_id)
    missing = Enum.reject(required, &slot_assigned?(account_map, &1))

    if missing == [], do: :ok, else: {:error, {:missing_posting_slots, missing}}
  end

  defp slot_assigned?(account_map, slot) do
    case Map.get(account_map, slot) do
      %{id: id} when is_binary(id) -> true
      _missing -> false
    end
  end

  defp latest_lines(tenant_id, document_id) do
    query =
      from(row in CanonicalVersion,
        where:
          row.tenant_id == ^tenant_id and row.document_id == ^document_id and row.latest == true,
        select: row.payload
      )

    case Repo.with_tenant(tenant_id, fn -> Repo.all(query) end) do
      [payload | _] -> Map.get(payload || %{}, "lines") || []
      [] -> []
    end
  end

  defp fresh_tenant(tenant) do
    case Repo.with_tenant(tenant.id, fn -> Repo.get(Tenant, tenant.id) end) do
      %Tenant{} = fresh -> fresh
      nil -> tenant
    end
  end
end
