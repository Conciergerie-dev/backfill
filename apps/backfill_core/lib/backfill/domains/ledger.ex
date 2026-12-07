# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Domains.Ledger do
  @moduledoc """
  Domain for chart of accounts, reference data, and journal entries.

  Includes accounts, vendors, classes, locations, payment methods, dimensions,
  and journal entries.
  """
  use Ash.Domain, otp_app: :backfill_core

  authorization do
    authorize(:when_requested)
  end

  resources do
    # ── Chart of Accounts & Reference Data ──────────────────────────────

    resource Backfill.Resources.Finance.Account do
      define(:create_canonical_account, action: :ingest)
      define(:update_canonical_account, action: :update)
      define(:get_canonical_account, action: :read, get_by: [:id])
      define(:list_canonical_accounts, action: :read)
      define(:assign_account_slot, action: :assign_slot)
      define(:clear_account_slot, action: :clear_slot)
      define(:get_account_by_slot, action: :by_slot, args: [:slot])
      define(:list_accounts_by_source, action: :by_source, args: [:source_system])
      define(:list_accounts_by_type, action: :by_type, args: [:account_type])
      define(:list_active_accounts_by_source, action: :active_by_source, args: [:source_system])
    end

    resource Backfill.Resources.Finance.Vendor do
      define(:create_canonical_vendor, action: :ingest)
      define(:get_canonical_vendor, action: :read, get_by: [:id])
      define(:list_canonical_vendors, action: :read)
      define(:search_vendors, action: :search, args: [:query])
    end

    resource Backfill.Resources.Finance.Class do
      define(:create_canonical_class, action: :ingest)
      define(:create_class, action: :create)
      define(:get_canonical_class, action: :read, get_by: [:id])
      define(:list_canonical_classes, action: :read)
      define(:list_active_classes, action: :active)
      define(:list_classes_by_source, action: :by_source, args: [:source_system])
      define(:list_active_classes_by_source, action: :active_by_source, args: [:source_system])
      define(:update_class, action: :update)
      define(:destroy_class, action: :destroy)
      define(:activate_class, action: :activate)
      define(:deactivate_class, action: :deactivate)
    end

    resource Backfill.Resources.Finance.Location do
      define(:create_canonical_location, action: :ingest)
      define(:create_location, action: :create)
      define(:get_canonical_location, action: :read, get_by: [:id])
      define(:list_canonical_locations, action: :read)
      define(:list_active_locations, action: :active)
      define(:list_locations_by_source, action: :by_source, args: [:source_system])

      define(:list_active_locations_by_source,
        action: :active_by_source,
        args: [:source_system]
      )

      define(:update_location, action: :update)
      define(:destroy_location, action: :destroy)
      define(:activate_location, action: :activate)
      define(:deactivate_location, action: :deactivate)
    end

    # Dimension definitions and values for FP&A slicing
    resource Backfill.Resources.Finance.DimensionDefinition do
      define(:create_dimension_definition, action: :create)
      define(:update_dimension_definition, action: :update)
      define(:get_dimension_definition, action: :read, get_by: [:id])
      define(:list_dimension_definitions, action: :read)
      define(:list_active_dimension_definitions, action: :active)
      define(:get_dimension_definition_by_key, action: :by_key, args: [:key])
      define(:list_dimensions_required_for_scope, action: :required_for_scope, args: [:scope])
      define(:activate_dimension_definition, action: :activate)
      define(:deactivate_dimension_definition, action: :deactivate)
      define(:destroy_dimension_definition, action: :destroy)
    end

    resource Backfill.Resources.Finance.DimensionValue do
      define(:create_dimension_value, action: :create)
      define(:update_dimension_value, action: :update)
      define(:get_dimension_value, action: :read, get_by: [:id])
      define(:list_dimension_values, action: :read)

      define(:list_dimension_values_for_definition,
        action: :for_definition,
        args: [:dimension_definition_id]
      )

      define(:list_active_dimension_values_for_definition,
        action: :active_for_definition,
        args: [:dimension_definition_id]
      )

      define(:list_dimension_value_children, action: :children_of, args: [:parent_id])

      define(:list_root_dimension_values,
        action: :roots_for_definition,
        args: [:dimension_definition_id]
      )

      define(:get_dimension_value_by_value,
        action: :by_value,
        args: [:dimension_definition_id, :value]
      )

      define(:activate_dimension_value, action: :activate)
      define(:deactivate_dimension_value, action: :deactivate)
      define(:destroy_dimension_value, action: :destroy)
    end

    resource Backfill.Resources.Finance.PaymentMethod do
      define(:create_canonical_payment_method, action: :ingest)
      define(:get_canonical_payment_method, action: :read, get_by: [:id])
      define(:list_canonical_payment_methods, action: :read)
      define(:list_payment_methods_by_source, action: :by_source, args: [:source_system])

      define(:list_active_payment_methods_by_source,
        action: :active_by_source,
        args: [:source_system]
      )
    end

    # ── Journal Entries ────────────────────────────────────────────────

    resource Backfill.Resources.Finance.JournalEntry do
      define(:create_journal_entry, action: :create)
      define(:read_one_journal_entry, action: :read, get_by: [:id])
      define(:list_journal_entries, action: :read)
      define(:post_journal_entry, action: :post)
      define(:update_draft_journal_entry, action: :update_draft)
      define(:update_journal_entry_memo, action: :update_memo)
      define(:mark_pending_reversal_journal_entry, action: :mark_pending_reversal)
      define(:mark_reversed_journal_entry, action: :mark_reversed)
      define(:mark_superseded_journal_entry, action: :mark_superseded)
      define(:update_approval_set_journal_entry, action: :update_approval_set)
      define(:delete_journal_entry, action: :destroy_draft)
    end

    resource Backfill.Resources.Finance.FxRevaluationRun do
      define(:upsert_fx_revaluation_run, action: :upsert)
      define(:list_fx_revaluation_runs, action: :read)
      define(:get_fx_revaluation_run, action: :read, get_by: [:id])
      define(:mark_fx_revaluation_posted, action: :mark_posted)
      define(:mark_fx_revaluation_pending_approval, action: :mark_pending_approval)
      define(:mark_fx_revaluation_reversed, action: :mark_reversed)
      define(:mark_fx_revaluation_blocked, action: :mark_blocked)
    end

    resource Backfill.Resources.Finance.FxRevaluationRequest do
      define(:approve_fx_revaluation_request, action: :approve)
      define(:get_fx_revaluation_request, action: :read, get_by: [:id])
      define(:list_fx_revaluation_requests, action: :read)
      define(:mark_fx_revaluation_request_processing, action: :mark_processing)
      define(:mark_fx_revaluation_request_completed, action: :mark_completed)
      define(:mark_fx_revaluation_request_failed, action: :mark_failed)
    end

    resource(Backfill.Resources.Finance.JournalEntryLine)
  end
end
