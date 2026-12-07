# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Domains.Stripe do
  @moduledoc """
  Domain for Stripe-specific financial resources.

  Includes payouts, disputes, transfers, fees, and other Stripe Connect and
  Capital resources.
  """
  use Ash.Domain, otp_app: :backfill_core

  authorization do
    authorize(:when_requested)
  end

  resources do
    resource Backfill.Resources.Finance.Payout do
      define(:create_canonical_payout, action: :ingest_payout)
      define(:get_canonical_payout, action: :read, get_by: [:id])
      define(:list_canonical_payouts, action: :read)
    end

    resource Backfill.Resources.Finance.Dispute do
      define(:create_canonical_dispute, action: :ingest)
      define(:get_canonical_dispute, action: :read, get_by: [:id])
      define(:list_canonical_disputes, action: :read)
    end

    # Stripe Connect resources
    resource Backfill.Resources.Finance.Transfer do
      define(:create_canonical_transfer, action: :ingest)
      define(:get_canonical_transfer, action: :read, get_by: [:id])
      define(:list_canonical_transfers, action: :read)
    end

    resource Backfill.Resources.Finance.ApplicationFee do
      define(:create_canonical_application_fee, action: :ingest)
      define(:get_canonical_application_fee, action: :read, get_by: [:id])
      define(:list_canonical_application_fees, action: :read)
    end

    resource Backfill.Resources.Finance.ApplicationFeeRefund do
      define(:create_canonical_application_fee_refund, action: :ingest)
      define(:get_canonical_application_fee_refund, action: :read, get_by: [:id])
      define(:list_canonical_application_fee_refunds, action: :read)
    end

    # Balance-transaction-only document types
    resource Backfill.Resources.Finance.StripeFee do
      define(:create_canonical_stripe_fee, action: :ingest)
      define(:get_canonical_stripe_fee, action: :read, get_by: [:id])
      define(:list_canonical_stripe_fees, action: :read)
    end

    resource Backfill.Resources.Finance.Adjustment do
      define(:create_canonical_adjustment, action: :ingest)
      define(:get_canonical_adjustment, action: :read, get_by: [:id])
      define(:list_canonical_adjustments, action: :read)
    end

    resource Backfill.Resources.Finance.Topup do
      define(:create_canonical_topup, action: :ingest)
      define(:get_canonical_topup, action: :read, get_by: [:id])
      define(:list_canonical_topups, action: :read)
    end

    resource Backfill.Resources.Finance.ReserveTransaction do
      define(:create_canonical_reserve_transaction, action: :ingest)
      define(:get_canonical_reserve_transaction, action: :read, get_by: [:id])
      define(:list_canonical_reserve_transactions, action: :read)
    end

    resource Backfill.Resources.Finance.PayoutReversal do
      define(:create_canonical_payout_reversal, action: :ingest)
      define(:get_canonical_payout_reversal, action: :read, get_by: [:id])
      define(:list_canonical_payout_reversals, action: :read)
    end

    resource Backfill.Resources.Finance.Contribution do
      define(:create_canonical_contribution, action: :ingest)
      define(:get_canonical_contribution, action: :read, get_by: [:id])
      define(:list_canonical_contributions, action: :read)
    end

    # Stripe Capital
    resource Backfill.Resources.Finance.CapitalTransaction do
      define(:create_canonical_capital_transaction, action: :ingest)
      define(:get_canonical_capital_transaction, action: :read, get_by: [:id])
      define(:list_canonical_capital_transactions, action: :read)
    end
  end
end
