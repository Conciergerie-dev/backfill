-- Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

DO $baseline$
BEGIN
ALTER TABLE ONLY public.finance_accounting_periods
    ADD CONSTRAINT accounting_periods_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.accounting_policies
    ADD CONSTRAINT accounting_policies_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.admin_audit_logs
    ADD CONSTRAINT admin_audit_logs_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.api_clients
    ADD CONSTRAINT api_clients_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.api_idempotency_records
    ADD CONSTRAINT api_idempotency_records_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.applied_policy_voids
    ADD CONSTRAINT applied_policy_voids_pkey PRIMARY KEY (version_id);

ALTER TABLE ONLY public.assistant_conversations
    ADD CONSTRAINT assistant_conversations_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.assistant_messages
    ADD CONSTRAINT assistant_messages_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.assistant_proposals
    ADD CONSTRAINT assistant_proposals_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.attachments
    ADD CONSTRAINT attachments_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.audit_logs
    ADD CONSTRAINT audit_events_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.bank_transaction_legacy_baselines
    ADD CONSTRAINT bank_transaction_legacy_baselines_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.bank_transaction_mutation_attempts
    ADD CONSTRAINT bank_transaction_mutation_attempts_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.bank_transaction_successor_attempts
    ADD CONSTRAINT bank_transaction_successor_attempts_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.batch_import_dedup
    ADD CONSTRAINT batch_import_dedup_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_customers
    ADD CONSTRAINT canonical_customers_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.canonical_versions
    ADD CONSTRAINT canonical_document_versions_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_invoices
    ADD CONSTRAINT canonical_invoices_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.canonical_mutations
    ADD CONSTRAINT canonical_mutations_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_payments
    ADD CONSTRAINT canonical_payments_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_items
    ADD CONSTRAINT canonical_products_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.connector_connections
    ADD CONSTRAINT connector_connections_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.connector_containment_transitions
    ADD CONSTRAINT connector_containment_transitions_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.connector_extensions
    ADD CONSTRAINT connector_extensions_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.connector_rate_limit_buckets
    ADD CONSTRAINT connector_rate_limit_buckets_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.currency_operational_events
    ADD CONSTRAINT currency_operational_events_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.digest_recipient_sends
    ADD CONSTRAINT digest_recipient_sends_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.digest_sends
    ADD CONSTRAINT digest_sends_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.document_edges
    ADD CONSTRAINT document_edges_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.document_lines
    ADD CONSTRAINT document_lines_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.egress_outbox
    ADD CONSTRAINT egress_outbox_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.execution_manifests
    ADD CONSTRAINT execution_manifests_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.extension_data
    ADD CONSTRAINT extension_data_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.extension_versions
    ADD CONSTRAINT extension_versions_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.extensions
    ADD CONSTRAINT extensions_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_accounts
    ADD CONSTRAINT finance_accounts_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_addresses
    ADD CONSTRAINT finance_addresses_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_adjustments
    ADD CONSTRAINT finance_adjustments_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_application_fee_refunds
    ADD CONSTRAINT finance_application_fee_refunds_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_application_fees
    ADD CONSTRAINT finance_application_fees_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_bank_accounts
    ADD CONSTRAINT finance_bank_accounts_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_bank_reconciliations
    ADD CONSTRAINT finance_bank_reconciliations_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_bank_transaction_rules
    ADD CONSTRAINT finance_bank_transaction_rules_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_bank_transactions
    ADD CONSTRAINT finance_bank_transactions_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_bank_transfers
    ADD CONSTRAINT finance_bank_transfers_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_bill_payments
    ADD CONSTRAINT finance_bill_payments_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_capital_transactions
    ADD CONSTRAINT finance_capital_transactions_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_classes
    ADD CONSTRAINT finance_classes_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_contributions
    ADD CONSTRAINT finance_contributions_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_credit_memos
    ADD CONSTRAINT finance_credit_memos_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_locations
    ADD CONSTRAINT finance_departments_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_deposits
    ADD CONSTRAINT finance_deposits_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_dimension_definitions
    ADD CONSTRAINT finance_dimension_definitions_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_dimension_values
    ADD CONSTRAINT finance_dimension_values_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_disputes
    ADD CONSTRAINT finance_disputes_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_exchange_rates
    ADD CONSTRAINT finance_exchange_rates_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_expenses
    ADD CONSTRAINT finance_expenses_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_fx_revaluation_requests
    ADD CONSTRAINT finance_fx_revaluation_requests_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_fx_revaluation_runs
    ADD CONSTRAINT finance_fx_revaluation_runs_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_inventory_adjustments
    ADD CONSTRAINT finance_inventory_adjustments_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_item_receipts
    ADD CONSTRAINT finance_item_receipts_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_payment_methods
    ADD CONSTRAINT finance_payment_methods_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_payout_reversals
    ADD CONSTRAINT finance_payout_reversals_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_payouts
    ADD CONSTRAINT finance_payouts_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_purchase_orders
    ADD CONSTRAINT finance_purchase_orders_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_quotes
    ADD CONSTRAINT finance_quotes_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_recurring_templates
    ADD CONSTRAINT finance_recurring_templates_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_refund_receipts
    ADD CONSTRAINT finance_refund_receipts_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_reserve_transactions
    ADD CONSTRAINT finance_reserve_transactions_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_sales_orders
    ADD CONSTRAINT finance_sales_orders_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_sales_receipts
    ADD CONSTRAINT finance_sales_receipts_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_stripe_fees
    ADD CONSTRAINT finance_stripe_fees_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_topups
    ADD CONSTRAINT finance_topups_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_transfers
    ADD CONSTRAINT finance_transfers_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_vendor_bills
    ADD CONSTRAINT finance_vendor_bills_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_vendor_credits
    ADD CONSTRAINT finance_vendor_credits_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_vendors
    ADD CONSTRAINT finance_vendors_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.import_jobs
    ADD CONSTRAINT import_jobs_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.inbox_tasks
    ADD CONSTRAINT inbox_tasks_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_journal_entries
    ADD CONSTRAINT journal_entries_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.finance_journal_entry_lines
    ADD CONSTRAINT journal_entry_lines_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.ledger_incident_transitions
    ADD CONSTRAINT ledger_incident_transitions_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.ledger_incidents
    ADD CONSTRAINT ledger_incidents_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.ledger_mutation_groups
    ADD CONSTRAINT ledger_mutation_groups_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.notification_event_deduplications
    ADD CONSTRAINT notification_event_deduplications_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.notification_preferences
    ADD CONSTRAINT notification_preferences_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.outbound_webhook_deliveries
    ADD CONSTRAINT outbound_webhook_deliveries_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.outbound_webhook_endpoints
    ADD CONSTRAINT outbound_webhook_endpoints_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.payment_link_checkout_sessions
    ADD CONSTRAINT payment_link_checkout_sessions_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.policy_runs
    ADD CONSTRAINT policy_runs_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.processed_webhook_events
    ADD CONSTRAINT processed_webhook_events_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.quarantine_records
    ADD CONSTRAINT quarantine_records_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.realtime_import_dedup
    ADD CONSTRAINT realtime_import_dedup_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.saved_views
    ADD CONSTRAINT saved_views_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.setup_progress
    ADD CONSTRAINT setup_progress_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.source_payloads
    ADD CONSTRAINT source_payloads_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.tenant_connections
    ADD CONSTRAINT tenant_connections_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.tenant_deletion_manifests
    ADD CONSTRAINT tenant_deletion_manifests_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.tenant_destinations
    ADD CONSTRAINT tenant_destinations_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.tenant_features
    ADD CONSTRAINT tenant_features_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.tenant_secrets
    ADD CONSTRAINT tenant_secrets_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.tenant_sync_cursors
    ADD CONSTRAINT tenant_sync_cursors_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.tenant_users
    ADD CONSTRAINT tenant_users_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.tenants
    ADD CONSTRAINT tenants_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.uploads
    ADD CONSTRAINT uploads_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.user_auth_tokens
    ADD CONSTRAINT user_auth_tokens_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.vault_key_isolation_canaries
    ADD CONSTRAINT vault_key_isolation_canaries_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.workflow_executions
    ADD CONSTRAINT workflow_executions_pkey PRIMARY KEY (id);
END
$baseline$;
