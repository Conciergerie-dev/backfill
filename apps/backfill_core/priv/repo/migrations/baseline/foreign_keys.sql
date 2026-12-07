-- Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

DO $baseline$
BEGIN
ALTER TABLE ONLY public.finance_accounting_periods
    ADD CONSTRAINT accounting_periods_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.accounting_policies
    ADD CONSTRAINT accounting_policies_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.admin_audit_logs
    ADD CONSTRAINT admin_audit_logs_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.users(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.api_clients
    ADD CONSTRAINT api_clients_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.api_idempotency_records
    ADD CONSTRAINT api_idempotency_records_api_client_id_fkey FOREIGN KEY (api_client_id) REFERENCES public.api_clients(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.api_idempotency_records
    ADD CONSTRAINT api_idempotency_records_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.applied_policy_voids
    ADD CONSTRAINT applied_policy_voids_tenant_id_document_id_version_id_fkey FOREIGN KEY (tenant_id, document_id, version_id) REFERENCES public.canonical_versions(tenant_id, document_id, id) ON DELETE CASCADE;

ALTER TABLE ONLY public.applied_policy_voids
    ADD CONSTRAINT applied_policy_voids_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.assistant_conversations
    ADD CONSTRAINT assistant_conversations_privacy_tenant_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE NOT VALID;

ALTER TABLE ONLY public.assistant_conversations
    ADD CONSTRAINT assistant_conversations_privacy_user_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE NOT VALID;

ALTER TABLE ONLY public.assistant_messages
    ADD CONSTRAINT assistant_messages_conversation_owner_fk FOREIGN KEY (tenant_id, conversation_id, user_id) REFERENCES public.assistant_conversations(tenant_id, id, user_id);

ALTER TABLE ONLY public.assistant_messages
    ADD CONSTRAINT assistant_messages_privacy_tenant_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE NOT VALID;

ALTER TABLE ONLY public.assistant_messages
    ADD CONSTRAINT assistant_messages_privacy_user_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE NOT VALID;

ALTER TABLE ONLY public.assistant_proposals
    ADD CONSTRAINT assistant_proposals_privacy_tenant_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE NOT VALID;

ALTER TABLE ONLY public.attachments
    ADD CONSTRAINT attachments_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.audit_logs
    ADD CONSTRAINT audit_logs_privacy_tenant_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE NOT VALID;

ALTER TABLE ONLY public.bank_transaction_mutation_attempts
    ADD CONSTRAINT bank_mutation_attempt_bank_transaction_fkey FOREIGN KEY (tenant_id, bank_transaction_id) REFERENCES public.finance_bank_transactions(tenant_id, id) ON DELETE RESTRICT;

ALTER TABLE ONLY public.bank_transaction_mutation_attempts
    ADD CONSTRAINT bank_mutation_attempt_edge_fkey FOREIGN KEY (tenant_id, document_edge_id) REFERENCES public.document_edges(tenant_id, id) ON DELETE CASCADE;

ALTER TABLE ONLY public.bank_transaction_mutation_attempts
    ADD CONSTRAINT bank_mutation_attempt_group_fkey FOREIGN KEY (tenant_id, mutation_group_id) REFERENCES public.ledger_mutation_groups(tenant_id, id) ON DELETE CASCADE;

ALTER TABLE ONLY public.bank_transaction_mutation_attempts
    ADD CONSTRAINT bank_mutation_attempt_predecessor_fkey FOREIGN KEY (tenant_id, predecessor_attempt_id) REFERENCES public.bank_transaction_mutation_attempts(tenant_id, id) ON DELETE CASCADE DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE ONLY public.bank_transaction_mutation_attempts
    ADD CONSTRAINT bank_mutation_attempt_reversal_fkey FOREIGN KEY (tenant_id, reverses_attempt_id) REFERENCES public.bank_transaction_mutation_attempts(tenant_id, id) ON DELETE CASCADE DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE ONLY public.bank_transaction_mutation_attempts
    ADD CONSTRAINT bank_mutation_attempt_root_fkey FOREIGN KEY (tenant_id, root_mutation_id) REFERENCES public.canonical_mutations(tenant_id, id) ON DELETE CASCADE;

ALTER TABLE ONLY public.bank_transaction_mutation_attempts
    ADD CONSTRAINT bank_mutation_attempt_target_version_fkey FOREIGN KEY (tenant_id, target_document_id, target_version_id) REFERENCES public.canonical_versions(tenant_id, document_id, id) ON DELETE CASCADE;

ALTER TABLE ONLY public.bank_transaction_legacy_baselines
    ADD CONSTRAINT bank_transaction_legacy_baseline_transaction_fkey FOREIGN KEY (tenant_id, bank_transaction_id) REFERENCES public.finance_bank_transactions(tenant_id, id) ON DELETE RESTRICT;

ALTER TABLE ONLY public.bank_transaction_legacy_baselines
    ADD CONSTRAINT bank_transaction_legacy_baselines_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.bank_transaction_mutation_attempts
    ADD CONSTRAINT bank_transaction_mutation_attempts_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.bank_transaction_successor_attempts
    ADD CONSTRAINT bank_transaction_successor_attempts_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.bank_transaction_successor_attempts
    ADD CONSTRAINT bank_transaction_successor_baseline_fkey FOREIGN KEY (tenant_id, legacy_baseline_id) REFERENCES public.bank_transaction_legacy_baselines(tenant_id, id) ON DELETE RESTRICT;

ALTER TABLE ONLY public.bank_transaction_successor_attempts
    ADD CONSTRAINT bank_transaction_successor_group_fkey FOREIGN KEY (tenant_id, mutation_group_id) REFERENCES public.ledger_mutation_groups(tenant_id, id) ON DELETE CASCADE;

ALTER TABLE ONLY public.bank_transaction_successor_attempts
    ADD CONSTRAINT bank_transaction_successor_posting_attempt_fkey FOREIGN KEY (tenant_id, posting_attempt_id) REFERENCES public.bank_transaction_mutation_attempts(tenant_id, id) ON DELETE RESTRICT;

ALTER TABLE ONLY public.bank_transaction_successor_attempts
    ADD CONSTRAINT bank_transaction_successor_predecessor_fkey FOREIGN KEY (tenant_id, predecessor_attempt_id) REFERENCES public.bank_transaction_successor_attempts(tenant_id, id) ON DELETE RESTRICT DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE ONLY public.bank_transaction_successor_attempts
    ADD CONSTRAINT bank_transaction_successor_transaction_fkey FOREIGN KEY (tenant_id, bank_transaction_id) REFERENCES public.finance_bank_transactions(tenant_id, id) ON DELETE RESTRICT;

ALTER TABLE ONLY public.batch_import_dedup
    ADD CONSTRAINT batch_import_dedup_privacy_tenant_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE NOT VALID;

ALTER TABLE ONLY public.canonical_versions
    ADD CONSTRAINT canonical_document_versions_parent_version_id_fkey FOREIGN KEY (parent_version_id) REFERENCES public.canonical_versions(id) DEFERRABLE;

ALTER TABLE ONLY public.canonical_versions
    ADD CONSTRAINT canonical_document_versions_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.canonical_mutations
    ADD CONSTRAINT canonical_mutations_causation_fkey FOREIGN KEY (tenant_id, causation_mutation_id) REFERENCES public.canonical_mutations(tenant_id, id) DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE ONLY public.canonical_mutations
    ADD CONSTRAINT canonical_mutations_expected_base_fkey FOREIGN KEY (tenant_id, document_id, expected_base_version_id) REFERENCES public.canonical_versions(tenant_id, document_id, id) DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE ONLY public.canonical_mutations
    ADD CONSTRAINT canonical_mutations_group_fkey FOREIGN KEY (tenant_id, mutation_group_id) REFERENCES public.ledger_mutation_groups(tenant_id, id);

ALTER TABLE ONLY public.canonical_mutations
    ADD CONSTRAINT canonical_mutations_result_fkey FOREIGN KEY (tenant_id, document_id, result_version_id) REFERENCES public.canonical_versions(tenant_id, document_id, id) DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE ONLY public.canonical_mutations
    ADD CONSTRAINT canonical_mutations_root_fkey FOREIGN KEY (tenant_id, root_mutation_id) REFERENCES public.canonical_mutations(tenant_id, id) DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE ONLY public.canonical_mutations
    ADD CONSTRAINT canonical_mutations_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.canonical_versions
    ADD CONSTRAINT canonical_versions_mutation_fkey FOREIGN KEY (tenant_id, mutation_id) REFERENCES public.canonical_mutations(tenant_id, id) DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE ONLY public.canonical_versions
    ADD CONSTRAINT canonical_versions_superseded_by_fkey FOREIGN KEY (superseded_by) REFERENCES public.canonical_versions(id) ON DELETE SET NULL DEFERRABLE;

ALTER TABLE ONLY public.connector_connections
    ADD CONSTRAINT connector_connections_active_incident_tenant_fkey FOREIGN KEY (tenant_id, active_ledger_incident_id) REFERENCES public.ledger_incidents(tenant_id, id) DEFERRABLE;

ALTER TABLE ONLY public.connector_connections
    ADD CONSTRAINT connector_connections_active_ledger_incident_id_fkey FOREIGN KEY (active_ledger_incident_id) REFERENCES public.ledger_incidents(id) DEFERRABLE;

ALTER TABLE ONLY public.connector_connections
    ADD CONSTRAINT connector_connections_connector_extension_id_fkey FOREIGN KEY (connector_extension_id) REFERENCES public.connector_extensions(id) ON DELETE RESTRICT;

ALTER TABLE ONLY public.connector_connections
    ADD CONSTRAINT connector_connections_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.connector_containment_transitions
    ADD CONSTRAINT connector_containment_transitions_connection_tenant_fkey FOREIGN KEY (tenant_id, connector_connection_id) REFERENCES public.connector_connections(tenant_id, id) ON DELETE CASCADE;

ALTER TABLE ONLY public.connector_containment_transitions
    ADD CONSTRAINT connector_containment_transitions_connector_connection_id_fkey FOREIGN KEY (connector_connection_id) REFERENCES public.connector_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.connector_containment_transitions
    ADD CONSTRAINT connector_containment_transitions_incident_tenant_fkey FOREIGN KEY (tenant_id, ledger_incident_id) REFERENCES public.ledger_incidents(tenant_id, id) ON DELETE CASCADE;

ALTER TABLE ONLY public.connector_containment_transitions
    ADD CONSTRAINT connector_containment_transitions_ledger_incident_id_fkey FOREIGN KEY (ledger_incident_id) REFERENCES public.ledger_incidents(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.connector_containment_transitions
    ADD CONSTRAINT connector_containment_transitions_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.connector_extensions
    ADD CONSTRAINT connector_extensions_extension_id_fkey FOREIGN KEY (extension_id) REFERENCES public.extensions(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.connector_extensions
    ADD CONSTRAINT connector_extensions_extension_version_id_fkey FOREIGN KEY (extension_version_id) REFERENCES public.extension_versions(id) ON DELETE RESTRICT;

ALTER TABLE ONLY public.connector_extensions
    ADD CONSTRAINT connector_extensions_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.currency_operational_events
    ADD CONSTRAINT currency_operational_events_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.digest_recipient_sends
    ADD CONSTRAINT digest_recipient_sends_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.digest_recipient_sends
    ADD CONSTRAINT digest_recipient_sends_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.digest_sends
    ADD CONSTRAINT digest_sends_privacy_tenant_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE NOT VALID;

ALTER TABLE ONLY public.document_edges
    ADD CONSTRAINT document_edges_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.document_lines
    ADD CONSTRAINT document_lines_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.document_lines
    ADD CONSTRAINT document_lines_version_id_fkey FOREIGN KEY (version_id) REFERENCES public.canonical_versions(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.egress_outbox
    ADD CONSTRAINT egress_outbox_document_version_id_fkey FOREIGN KEY (document_version_id) REFERENCES public.canonical_versions(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.egress_outbox
    ADD CONSTRAINT egress_outbox_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.execution_manifests
    ADD CONSTRAINT execution_manifests_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.extension_data
    ADD CONSTRAINT extension_data_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.extension_versions
    ADD CONSTRAINT extension_versions_extension_id_fkey FOREIGN KEY (extension_id) REFERENCES public.extensions(id) ON DELETE RESTRICT DEFERRABLE;

ALTER TABLE ONLY public.extension_versions
    ADD CONSTRAINT extension_versions_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.extensions
    ADD CONSTRAINT extensions_active_version_id_fkey FOREIGN KEY (active_version_id) REFERENCES public.extension_versions(id) ON DELETE RESTRICT DEFERRABLE;

ALTER TABLE ONLY public.extensions
    ADD CONSTRAINT extensions_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_accounting_periods
    ADD CONSTRAINT finance_accounting_periods_closing_entry_id_fkey FOREIGN KEY (closing_entry_id) REFERENCES public.finance_journal_entries(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_accounts
    ADD CONSTRAINT finance_accounts_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_accounts
    ADD CONSTRAINT finance_accounts_parent_account_id_fkey FOREIGN KEY (parent_account_id) REFERENCES public.finance_accounts(id) ON DELETE SET NULL DEFERRABLE;

ALTER TABLE ONLY public.finance_accounts
    ADD CONSTRAINT finance_accounts_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_addresses
    ADD CONSTRAINT finance_addresses_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_adjustments
    ADD CONSTRAINT finance_adjustments_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_adjustments
    ADD CONSTRAINT finance_adjustments_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_application_fee_refunds
    ADD CONSTRAINT finance_application_fee_refunds_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_application_fee_refunds
    ADD CONSTRAINT finance_application_fee_refunds_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_application_fees
    ADD CONSTRAINT finance_application_fees_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_application_fees
    ADD CONSTRAINT finance_application_fees_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_bank_accounts
    ADD CONSTRAINT finance_bank_accounts_gl_account_id_fkey FOREIGN KEY (gl_account_id) REFERENCES public.finance_accounts(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_bank_accounts
    ADD CONSTRAINT finance_bank_accounts_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_bank_reconciliations
    ADD CONSTRAINT finance_bank_reconciliations_privacy_tenant_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE NOT VALID;

ALTER TABLE ONLY public.finance_bank_transaction_rules
    ADD CONSTRAINT finance_bank_transaction_rules_bank_account_id_fkey FOREIGN KEY (bank_account_id) REFERENCES public.finance_bank_accounts(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_bank_transaction_rules
    ADD CONSTRAINT finance_bank_transaction_rules_expense_account_id_fkey FOREIGN KEY (expense_account_id) REFERENCES public.finance_accounts(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_bank_transaction_rules
    ADD CONSTRAINT finance_bank_transaction_rules_income_account_id_fkey FOREIGN KEY (revenue_account_id) REFERENCES public.finance_accounts(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_bank_transaction_rules
    ADD CONSTRAINT finance_bank_transaction_rules_privacy_tenant_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE NOT VALID;

ALTER TABLE ONLY public.finance_bank_transaction_rules
    ADD CONSTRAINT finance_bank_transaction_rules_transfer_account_id_fkey FOREIGN KEY (transfer_account_id) REFERENCES public.finance_accounts(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_bank_transactions
    ADD CONSTRAINT finance_bank_transactions_bank_account_id_fkey FOREIGN KEY (bank_account_id) REFERENCES public.finance_bank_accounts(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_bank_transactions
    ADD CONSTRAINT finance_bank_transactions_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES public.finance_customers(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_bank_transactions
    ADD CONSTRAINT finance_bank_transactions_expense_account_id_fkey FOREIGN KEY (expense_account_id) REFERENCES public.finance_accounts(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_bank_transactions
    ADD CONSTRAINT finance_bank_transactions_income_account_id_fkey FOREIGN KEY (revenue_account_id) REFERENCES public.finance_accounts(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_bank_transactions
    ADD CONSTRAINT finance_bank_transactions_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_bank_transactions
    ADD CONSTRAINT finance_bank_transactions_transfer_account_id_fkey FOREIGN KEY (transfer_account_id) REFERENCES public.finance_accounts(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_bank_transactions
    ADD CONSTRAINT finance_bank_transactions_vendor_id_fkey FOREIGN KEY (vendor_id) REFERENCES public.finance_vendors(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_bank_transfers
    ADD CONSTRAINT finance_bank_transfers_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_bank_transfers
    ADD CONSTRAINT finance_bank_transfers_from_account_id_fkey FOREIGN KEY (from_account_id) REFERENCES public.finance_accounts(id);

ALTER TABLE ONLY public.finance_bank_transfers
    ADD CONSTRAINT finance_bank_transfers_residual_account_id_fkey FOREIGN KEY (residual_account_id) REFERENCES public.finance_accounts(id) ON DELETE RESTRICT;

ALTER TABLE ONLY public.finance_bank_transfers
    ADD CONSTRAINT finance_bank_transfers_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_bank_transfers
    ADD CONSTRAINT finance_bank_transfers_to_account_id_fkey FOREIGN KEY (to_account_id) REFERENCES public.finance_accounts(id);

ALTER TABLE ONLY public.finance_bill_payments
    ADD CONSTRAINT finance_bill_payments_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_bill_payments
    ADD CONSTRAINT finance_bill_payments_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_bill_payments
    ADD CONSTRAINT finance_bill_payments_tenant_payment_account_fkey FOREIGN KEY (tenant_id, payment_account_id) REFERENCES public.finance_accounts(tenant_id, id) ON DELETE RESTRICT;

ALTER TABLE ONLY public.finance_capital_transactions
    ADD CONSTRAINT finance_capital_transactions_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_capital_transactions
    ADD CONSTRAINT finance_capital_transactions_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_classes
    ADD CONSTRAINT finance_classes_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_classes
    ADD CONSTRAINT finance_classes_privacy_tenant_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE NOT VALID;

ALTER TABLE ONLY public.finance_contributions
    ADD CONSTRAINT finance_contributions_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_contributions
    ADD CONSTRAINT finance_contributions_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_credit_memos
    ADD CONSTRAINT finance_credit_memos_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_credit_memos
    ADD CONSTRAINT finance_credit_memos_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES public.finance_customers(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_credit_memos
    ADD CONSTRAINT finance_credit_memos_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_customers
    ADD CONSTRAINT finance_customers_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_customers
    ADD CONSTRAINT finance_customers_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_locations
    ADD CONSTRAINT finance_departments_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_deposits
    ADD CONSTRAINT finance_deposits_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_deposits
    ADD CONSTRAINT finance_deposits_deposit_to_account_id_fkey FOREIGN KEY (deposit_to_account_id) REFERENCES public.finance_accounts(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_deposits
    ADD CONSTRAINT finance_deposits_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_dimension_definitions
    ADD CONSTRAINT finance_dimension_definitions_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_dimension_values
    ADD CONSTRAINT finance_dimension_values_dimension_definition_id_fkey FOREIGN KEY (dimension_definition_id) REFERENCES public.finance_dimension_definitions(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_dimension_values
    ADD CONSTRAINT finance_dimension_values_parent_id_fkey FOREIGN KEY (parent_id) REFERENCES public.finance_dimension_values(id) ON DELETE SET NULL DEFERRABLE;

ALTER TABLE ONLY public.finance_dimension_values
    ADD CONSTRAINT finance_dimension_values_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_disputes
    ADD CONSTRAINT finance_disputes_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_disputes
    ADD CONSTRAINT finance_disputes_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_exchange_rates
    ADD CONSTRAINT finance_exchange_rates_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_expenses
    ADD CONSTRAINT finance_expenses_bank_transaction_id_fkey FOREIGN KEY (bank_transaction_id) REFERENCES public.finance_bank_transactions(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_expenses
    ADD CONSTRAINT finance_expenses_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_expenses
    ADD CONSTRAINT finance_expenses_expense_account_id_fkey FOREIGN KEY (expense_account_id) REFERENCES public.finance_accounts(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_expenses
    ADD CONSTRAINT finance_expenses_payment_account_id_fkey FOREIGN KEY (payment_account_id) REFERENCES public.finance_accounts(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_expenses
    ADD CONSTRAINT finance_expenses_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_fx_revaluation_requests
    ADD CONSTRAINT finance_fx_revaluation_requests_api_client_id_fkey FOREIGN KEY (api_client_id) REFERENCES public.api_clients(id);

ALTER TABLE ONLY public.finance_fx_revaluation_requests
    ADD CONSTRAINT finance_fx_revaluation_requests_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id);

ALTER TABLE ONLY public.finance_fx_revaluation_runs
    ADD CONSTRAINT finance_fx_revaluation_runs_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.finance_accounts(id);

ALTER TABLE ONLY public.finance_fx_revaluation_runs
    ADD CONSTRAINT finance_fx_revaluation_runs_canonical_document_version_id_fkey FOREIGN KEY (canonical_document_version_id) REFERENCES public.canonical_versions(id);

ALTER TABLE ONLY public.finance_fx_revaluation_runs
    ADD CONSTRAINT finance_fx_revaluation_runs_journal_entry_id_fkey FOREIGN KEY (journal_entry_id) REFERENCES public.finance_journal_entries(id);

ALTER TABLE ONLY public.finance_fx_revaluation_runs
    ADD CONSTRAINT finance_fx_revaluation_runs_request_id_fkey FOREIGN KEY (request_id) REFERENCES public.finance_fx_revaluation_requests(id);

ALTER TABLE ONLY public.finance_fx_revaluation_runs
    ADD CONSTRAINT finance_fx_revaluation_runs_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id);

ALTER TABLE ONLY public.finance_inventory_adjustments
    ADD CONSTRAINT finance_inventory_adjustments_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_inventory_adjustments
    ADD CONSTRAINT finance_inventory_adjustments_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_invoices
    ADD CONSTRAINT finance_invoices_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_invoices
    ADD CONSTRAINT finance_invoices_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_item_receipts
    ADD CONSTRAINT finance_item_receipts_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_item_receipts
    ADD CONSTRAINT finance_item_receipts_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_items
    ADD CONSTRAINT finance_items_asset_account_id_fkey FOREIGN KEY (asset_account_id) REFERENCES public.finance_accounts(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_items
    ADD CONSTRAINT finance_items_cogs_account_id_fkey FOREIGN KEY (cogs_account_id) REFERENCES public.finance_accounts(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_items
    ADD CONSTRAINT finance_items_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_items
    ADD CONSTRAINT finance_items_expense_account_id_fkey FOREIGN KEY (expense_account_id) REFERENCES public.finance_accounts(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_items
    ADD CONSTRAINT finance_items_income_account_id_fkey FOREIGN KEY (revenue_account_id) REFERENCES public.finance_accounts(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_items
    ADD CONSTRAINT finance_items_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_journal_entry_lines
    ADD CONSTRAINT finance_journal_entry_lines_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.finance_accounts(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_locations
    ADD CONSTRAINT finance_locations_privacy_tenant_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE NOT VALID;

ALTER TABLE ONLY public.finance_payment_methods
    ADD CONSTRAINT finance_payment_methods_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_payment_methods
    ADD CONSTRAINT finance_payment_methods_privacy_tenant_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE NOT VALID;

ALTER TABLE ONLY public.finance_payments
    ADD CONSTRAINT finance_payments_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_payments
    ADD CONSTRAINT finance_payments_deposit_account_id_fkey FOREIGN KEY (deposit_account_id) REFERENCES public.finance_accounts(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.finance_payments
    ADD CONSTRAINT finance_payments_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_payout_reversals
    ADD CONSTRAINT finance_payout_reversals_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_payout_reversals
    ADD CONSTRAINT finance_payout_reversals_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_payouts
    ADD CONSTRAINT finance_payouts_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_payouts
    ADD CONSTRAINT finance_payouts_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_purchase_orders
    ADD CONSTRAINT finance_purchase_orders_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_purchase_orders
    ADD CONSTRAINT finance_purchase_orders_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_quotes
    ADD CONSTRAINT finance_quotes_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_quotes
    ADD CONSTRAINT finance_quotes_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_recurring_templates
    ADD CONSTRAINT finance_recurring_templates_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_refund_receipts
    ADD CONSTRAINT finance_refund_receipts_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_refund_receipts
    ADD CONSTRAINT finance_refund_receipts_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_reserve_transactions
    ADD CONSTRAINT finance_reserve_transactions_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_reserve_transactions
    ADD CONSTRAINT finance_reserve_transactions_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_sales_orders
    ADD CONSTRAINT finance_sales_orders_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_sales_orders
    ADD CONSTRAINT finance_sales_orders_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_sales_receipts
    ADD CONSTRAINT finance_sales_receipts_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_sales_receipts
    ADD CONSTRAINT finance_sales_receipts_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_stripe_fees
    ADD CONSTRAINT finance_stripe_fees_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_stripe_fees
    ADD CONSTRAINT finance_stripe_fees_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_topups
    ADD CONSTRAINT finance_topups_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_topups
    ADD CONSTRAINT finance_topups_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_transfers
    ADD CONSTRAINT finance_transfers_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_transfers
    ADD CONSTRAINT finance_transfers_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_vendor_bills
    ADD CONSTRAINT finance_vendor_bills_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_vendor_bills
    ADD CONSTRAINT finance_vendor_bills_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_vendor_credits
    ADD CONSTRAINT finance_vendor_credits_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_vendor_credits
    ADD CONSTRAINT finance_vendor_credits_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_vendors
    ADD CONSTRAINT finance_vendors_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.tenant_connections(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_vendors
    ADD CONSTRAINT finance_vendors_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.import_jobs
    ADD CONSTRAINT import_jobs_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.inbox_tasks
    ADD CONSTRAINT inbox_tasks_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_journal_entries
    ADD CONSTRAINT journal_entries_policy_id_fkey FOREIGN KEY (policy_id) REFERENCES public.policy_runs(id) DEFERRABLE;

ALTER TABLE ONLY public.finance_journal_entries
    ADD CONSTRAINT journal_entries_reverses_entry_id_fkey FOREIGN KEY (reverses_entry_id) REFERENCES public.finance_journal_entries(id) DEFERRABLE;

ALTER TABLE ONLY public.finance_journal_entries
    ADD CONSTRAINT journal_entries_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_journal_entry_lines
    ADD CONSTRAINT journal_entry_lines_journal_entry_id_fkey FOREIGN KEY (journal_entry_id) REFERENCES public.finance_journal_entries(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.finance_journal_entry_lines
    ADD CONSTRAINT journal_entry_lines_source_version_id_fkey FOREIGN KEY (source_version_id) REFERENCES public.canonical_versions(id);

ALTER TABLE ONLY public.finance_journal_entry_lines
    ADD CONSTRAINT journal_entry_lines_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.ledger_incident_transitions
    ADD CONSTRAINT ledger_incident_transitions_incident_tenant_fkey FOREIGN KEY (tenant_id, ledger_incident_id) REFERENCES public.ledger_incidents(tenant_id, id) ON DELETE CASCADE;

ALTER TABLE ONLY public.ledger_incident_transitions
    ADD CONSTRAINT ledger_incident_transitions_ledger_incident_id_fkey FOREIGN KEY (ledger_incident_id) REFERENCES public.ledger_incidents(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.ledger_incident_transitions
    ADD CONSTRAINT ledger_incident_transitions_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.ledger_incidents
    ADD CONSTRAINT ledger_incidents_canonical_connection_tenant_fkey FOREIGN KEY (tenant_id, canonical_connection_id) REFERENCES public.tenant_connections(tenant_id, id);

ALTER TABLE ONLY public.ledger_incidents
    ADD CONSTRAINT ledger_incidents_connector_connection_tenant_fkey FOREIGN KEY (tenant_id, connector_connection_id) REFERENCES public.connector_connections(tenant_id, id) DEFERRABLE;

ALTER TABLE ONLY public.ledger_incidents
    ADD CONSTRAINT ledger_incidents_selected_group_tenant_fkey FOREIGN KEY (tenant_id, selected_mutation_group_id) REFERENCES public.ledger_mutation_groups(tenant_id, id);

ALTER TABLE ONLY public.ledger_incidents
    ADD CONSTRAINT ledger_incidents_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.ledger_mutation_groups
    ADD CONSTRAINT ledger_mutation_groups_parent_fkey FOREIGN KEY (tenant_id, parent_group_id) REFERENCES public.ledger_mutation_groups(tenant_id, id) DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE ONLY public.ledger_mutation_groups
    ADD CONSTRAINT ledger_mutation_groups_root_fkey FOREIGN KEY (tenant_id, root_group_id) REFERENCES public.ledger_mutation_groups(tenant_id, id) DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE ONLY public.ledger_mutation_groups
    ADD CONSTRAINT ledger_mutation_groups_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.notification_event_deduplications
    ADD CONSTRAINT notification_event_deduplications_privacy_tenant_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE NOT VALID;

ALTER TABLE ONLY public.notification_preferences
    ADD CONSTRAINT notification_preferences_privacy_tenant_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE NOT VALID;

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.outbound_webhook_deliveries
    ADD CONSTRAINT outbound_webhook_deliveries_endpoint_id_fkey FOREIGN KEY (endpoint_id) REFERENCES public.outbound_webhook_endpoints(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.outbound_webhook_deliveries
    ADD CONSTRAINT outbound_webhook_deliveries_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.outbound_webhook_endpoints
    ADD CONSTRAINT outbound_webhook_endpoints_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.payment_link_checkout_sessions
    ADD CONSTRAINT payment_link_checkout_sessions_extension_data_id_fkey FOREIGN KEY (extension_data_id) REFERENCES public.extension_data(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.payment_link_checkout_sessions
    ADD CONSTRAINT payment_link_checkout_sessions_invoice_id_fkey FOREIGN KEY (invoice_id) REFERENCES public.finance_invoices(id) ON DELETE RESTRICT;

ALTER TABLE ONLY public.payment_link_checkout_sessions
    ADD CONSTRAINT payment_link_checkout_sessions_invoice_version_id_fkey FOREIGN KEY (invoice_version_id) REFERENCES public.canonical_versions(id) ON DELETE RESTRICT;

ALTER TABLE ONLY public.payment_link_checkout_sessions
    ADD CONSTRAINT payment_link_checkout_sessions_mutation_group_id_fkey FOREIGN KEY (mutation_group_id) REFERENCES public.ledger_mutation_groups(id) ON DELETE RESTRICT;

ALTER TABLE ONLY public.payment_link_checkout_sessions
    ADD CONSTRAINT payment_link_checkout_sessions_mutation_id_fkey FOREIGN KEY (mutation_id) REFERENCES public.canonical_mutations(id) ON DELETE RESTRICT;

ALTER TABLE ONLY public.payment_link_checkout_sessions
    ADD CONSTRAINT payment_link_checkout_sessions_payment_id_fkey FOREIGN KEY (payment_id) REFERENCES public.finance_payments(id) ON DELETE RESTRICT;

ALTER TABLE ONLY public.payment_link_checkout_sessions
    ADD CONSTRAINT payment_link_checkout_sessions_payment_version_id_fkey FOREIGN KEY (payment_version_id) REFERENCES public.canonical_versions(id) ON DELETE RESTRICT;

ALTER TABLE ONLY public.payment_link_checkout_sessions
    ADD CONSTRAINT payment_link_checkout_sessions_result_version_id_fkey FOREIGN KEY (result_version_id) REFERENCES public.canonical_versions(id) ON DELETE RESTRICT;

ALTER TABLE ONLY public.payment_link_checkout_sessions
    ADD CONSTRAINT payment_link_checkout_sessions_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.policy_runs
    ADD CONSTRAINT policy_runs_canonical_document_version_id_fkey FOREIGN KEY (canonical_document_version_id) REFERENCES public.canonical_versions(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.policy_runs
    ADD CONSTRAINT policy_runs_journal_entry_id_fkey FOREIGN KEY (journal_entry_id) REFERENCES public.finance_journal_entries(id) ON DELETE SET NULL DEFERRABLE;

ALTER TABLE ONLY public.policy_runs
    ADD CONSTRAINT policy_runs_reversal_entry_id_fkey FOREIGN KEY (reversal_entry_id) REFERENCES public.finance_journal_entries(id) ON DELETE SET NULL DEFERRABLE;

ALTER TABLE ONLY public.policy_runs
    ADD CONSTRAINT policy_runs_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.quarantine_records
    ADD CONSTRAINT quarantine_records_import_job_id_fkey FOREIGN KEY (import_job_id) REFERENCES public.import_jobs(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.quarantine_records
    ADD CONSTRAINT quarantine_records_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.realtime_import_dedup
    ADD CONSTRAINT realtime_import_dedup_privacy_tenant_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE NOT VALID;

ALTER TABLE ONLY public.saved_views
    ADD CONSTRAINT saved_views_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.source_payloads
    ADD CONSTRAINT source_payloads_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.source_payloads
    ADD CONSTRAINT source_payloads_version_id_fkey FOREIGN KEY (version_id) REFERENCES public.canonical_versions(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.tenant_connections
    ADD CONSTRAINT tenant_connections_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.tenant_destinations
    ADD CONSTRAINT tenant_destinations_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.tenant_features
    ADD CONSTRAINT tenant_features_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.tenant_secrets
    ADD CONSTRAINT tenant_secrets_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.tenant_sync_cursors
    ADD CONSTRAINT tenant_sync_cursors_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.tenant_users
    ADD CONSTRAINT tenant_users_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.tenant_users
    ADD CONSTRAINT tenant_users_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.uploads
    ADD CONSTRAINT uploads_privacy_tenant_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE NOT VALID;

ALTER TABLE ONLY public.user_auth_tokens
    ADD CONSTRAINT user_auth_tokens_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_default_tenant_id_fkey FOREIGN KEY (default_tenant_id) REFERENCES public.tenants(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.workflow_executions
    ADD CONSTRAINT workflow_executions_document_version_id_fkey FOREIGN KEY (document_version_id) REFERENCES public.canonical_versions(id);

ALTER TABLE ONLY public.workflow_executions
    ADD CONSTRAINT workflow_executions_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES public.tenants(id) ON DELETE CASCADE;
END
$baseline$;
