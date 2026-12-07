-- Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

DO $baseline$
BEGIN
CREATE INDEX accounting_policies_category_index ON public.accounting_policies USING btree (category);

CREATE INDEX accounting_policies_policy_type_index ON public.accounting_policies USING btree (policy_type);

CREATE INDEX accounting_policies_status_index ON public.accounting_policies USING btree (status);

CREATE INDEX accounting_policies_template_key_index ON public.accounting_policies USING btree (template_key);

CREATE INDEX accounting_policies_tenant_id_index ON public.accounting_policies USING btree (tenant_id);

CREATE UNIQUE INDEX accounting_policies_tenant_id_name_index ON public.accounting_policies USING btree (tenant_id, name);

CREATE INDEX accounting_policies_tenant_id_status_priority_index ON public.accounting_policies USING btree (tenant_id, status, priority);

CREATE INDEX admin_audit_logs_action_index ON public.admin_audit_logs USING btree (action);

CREATE INDEX admin_audit_logs_actor_id_index ON public.admin_audit_logs USING btree (actor_id);

CREATE INDEX admin_audit_logs_inserted_at_index ON public.admin_audit_logs USING btree (inserted_at);

CREATE INDEX api_clients_expires_at_index ON public.api_clients USING btree (expires_at);

CREATE INDEX api_clients_tenant_id_index ON public.api_clients USING btree (tenant_id);

CREATE INDEX api_clients_tenant_id_revoked_at_index ON public.api_clients USING btree (tenant_id, revoked_at);

CREATE UNIQUE INDEX api_clients_token_hash_index ON public.api_clients USING btree (token_hash);

CREATE INDEX api_idempotency_records_api_client_id_index ON public.api_idempotency_records USING btree (api_client_id);

CREATE UNIQUE INDEX api_idempotency_records_key_index ON public.api_idempotency_records USING btree (tenant_id, api_client_id, key_hash);

CREATE INDEX api_idempotency_records_tenant_id_expires_at_index ON public.api_idempotency_records USING btree (tenant_id, expires_at);

CREATE INDEX applied_policy_voids_tenant_id_document_id_index ON public.applied_policy_voids USING btree (tenant_id, document_id);

CREATE UNIQUE INDEX assistant_conversations_tenant_id_id_user_id_index ON public.assistant_conversations USING btree (tenant_id, id, user_id);

CREATE INDEX assistant_conversations_tenant_id_user_id_updated_at_index ON public.assistant_conversations USING btree (tenant_id, user_id, updated_at);

CREATE INDEX assistant_messages_tenant_id_conversation_id_inserted_at_index ON public.assistant_messages USING btree (tenant_id, conversation_id, inserted_at);

CREATE UNIQUE INDEX assistant_proposals_unique_command_index ON public.assistant_proposals USING btree (tenant_id, command_key);

CREATE INDEX attachments_record_idx ON public.attachments USING btree (tenant_id, record_type, record_id);

CREATE UNIQUE INDEX attachments_storage_path_unique_idx ON public.attachments USING btree (tenant_id, record_type, record_id, storage_path);

CREATE UNIQUE INDEX bank_transaction_legacy_baselines_tenant_id_id_index ON public.bank_transaction_legacy_baselines USING btree (tenant_id, id);

CREATE UNIQUE INDEX bank_transaction_legacy_baselines_transaction_index ON public.bank_transaction_legacy_baselines USING btree (tenant_id, bank_transaction_id);

CREATE UNIQUE INDEX bank_transaction_mutation_attempts_group_item_index ON public.bank_transaction_mutation_attempts USING btree (tenant_id, mutation_group_id, item_key);

CREATE UNIQUE INDEX bank_transaction_mutation_attempts_predecessor_index ON public.bank_transaction_mutation_attempts USING btree (tenant_id, predecessor_attempt_id) WHERE (predecessor_attempt_id IS NOT NULL);

CREATE UNIQUE INDEX bank_transaction_mutation_attempts_reversal_index ON public.bank_transaction_mutation_attempts USING btree (tenant_id, reverses_attempt_id) WHERE (reverses_attempt_id IS NOT NULL);

CREATE UNIQUE INDEX bank_transaction_mutation_attempts_root_mutation_index ON public.bank_transaction_mutation_attempts USING btree (tenant_id, root_mutation_id);

CREATE UNIQUE INDEX bank_transaction_mutation_attempts_tenant_id_id_index ON public.bank_transaction_mutation_attempts USING btree (tenant_id, id);

CREATE INDEX bank_transaction_mutation_attempts_transaction_index ON public.bank_transaction_mutation_attempts USING btree (tenant_id, bank_transaction_id);

CREATE UNIQUE INDEX bank_transaction_successor_attempts_group_index ON public.bank_transaction_successor_attempts USING btree (tenant_id, mutation_group_id);

CREATE UNIQUE INDEX bank_transaction_successor_attempts_predecessor_index ON public.bank_transaction_successor_attempts USING btree (tenant_id, predecessor_attempt_id) WHERE (predecessor_attempt_id IS NOT NULL);

CREATE UNIQUE INDEX bank_transaction_successor_attempts_tenant_id_id_index ON public.bank_transaction_successor_attempts USING btree (tenant_id, id);

CREATE INDEX batch_import_dedup_inserted_at_index ON public.batch_import_dedup USING btree (inserted_at);

CREATE UNIQUE INDEX batch_import_dedup_tenant_connector_connection_natural_key_uniq ON public.batch_import_dedup USING btree (tenant_id, connector, connection_id, natural_key);

CREATE INDEX batch_import_dedup_tenant_connector_promoted_index ON public.batch_import_dedup USING btree (tenant_id, connector, promoted_at);

CREATE UNIQUE INDEX canonical_mutations_document_sequence_index ON public.canonical_mutations USING btree (tenant_id, document_id, document_sequence);

CREATE UNIQUE INDEX canonical_mutations_event_idempotency_index ON public.canonical_mutations USING btree (tenant_id, mutation_group_id, event_idempotency_scope, event_idempotency_key_hash);

CREATE UNIQUE INDEX canonical_mutations_group_ordinal_index ON public.canonical_mutations USING btree (tenant_id, mutation_group_id, group_ordinal);

CREATE UNIQUE INDEX canonical_mutations_result_version_index ON public.canonical_mutations USING btree (tenant_id, result_version_id) WHERE (result_version_id IS NOT NULL);

CREATE UNIQUE INDEX canonical_mutations_tenant_id_id_index ON public.canonical_mutations USING btree (tenant_id, id);

CREATE UNIQUE INDEX canonical_products_source_identity_index ON public.finance_items USING btree (tenant_id, source_system, source_id);

CREATE UNIQUE INDEX canonical_versions_document_sequence_unique ON public.canonical_versions USING btree (tenant_id, document_id, version_sequence) WHERE (version_sequence IS NOT NULL);

CREATE INDEX canonical_versions_document_type_index ON public.canonical_versions USING btree (document_type);

CREATE UNIQUE INDEX canonical_versions_legacy_event_claim_index ON public.canonical_versions USING btree (tenant_id, legacy_event_claim_digest) WHERE (legacy_event_claim_digest IS NOT NULL);

CREATE UNIQUE INDEX canonical_versions_mutation_index ON public.canonical_versions USING btree (tenant_id, mutation_id) WHERE (mutation_id IS NOT NULL);

CREATE UNIQUE INDEX canonical_versions_tenant_document_id_index ON public.canonical_versions USING btree (tenant_id, document_id, id);

CREATE UNIQUE INDEX canonical_versions_version_hash_index ON public.canonical_versions USING btree (tenant_id, document_id, payload_hash) WHERE ((mutation_id IS NULL) AND (legacy_event_claim_digest IS NULL));

CREATE INDEX cd_versions_current_index ON public.canonical_versions USING btree (tenant_id, document_id) WHERE (superseded_by IS NULL);

CREATE UNIQUE INDEX cd_versions_latest_unique ON public.canonical_versions USING btree (document_id) WHERE (latest = true);

CREATE INDEX cd_versions_status_index ON public.canonical_versions USING btree (tenant_id, document_status);

CREATE INDEX cd_versions_tenant_document_recorded_index ON public.canonical_versions USING btree (tenant_id, document_id, recorded_at);

CREATE INDEX cd_versions_tombstone_index ON public.canonical_versions USING btree (tenant_id, version_type) WHERE (version_type = 'tombstone'::public.version_type);

CREATE INDEX connector_connections_provider_account_idx ON public.connector_connections USING btree (tenant_id, provider, provider_account_id);

CREATE INDEX connector_connections_status_idx ON public.connector_connections USING btree (tenant_id, connector_key, status);

CREATE UNIQUE INDEX connector_connections_tenant_id_id_index ON public.connector_connections USING btree (tenant_id, id);

CREATE UNIQUE INDEX connector_connections_unique_connection ON public.connector_connections USING btree (tenant_id, connector_key, connection_id);

CREATE UNIQUE INDEX connector_containment_transitions_connection_sequence_index ON public.connector_containment_transitions USING btree (tenant_id, connector_connection_id, sequence);

CREATE UNIQUE INDEX connector_containment_transitions_tenant_event_index ON public.connector_containment_transitions USING btree (tenant_id, event_id);

CREATE INDEX connector_extensions_key_version_idx ON public.connector_extensions USING btree (tenant_id, connector_key, version);

CREATE INDEX connector_extensions_provider_idx ON public.connector_extensions USING btree (tenant_id, provider);

CREATE UNIQUE INDEX connector_extensions_unique_extension_version ON public.connector_extensions USING btree (tenant_id, extension_version_id);

CREATE INDEX connector_rate_limit_buckets_provider_index ON public.connector_rate_limit_buckets USING btree (provider);

CREATE INDEX connector_rate_limit_buckets_reset_at_index ON public.connector_rate_limit_buckets USING btree (reset_at);

CREATE UNIQUE INDEX connector_rate_limit_buckets_scope_key_index ON public.connector_rate_limit_buckets USING btree (scope, scope_key);

CREATE INDEX currency_operational_events_tenant_currency_time_index ON public.currency_operational_events USING btree (tenant_id, currency, occurred_at);

CREATE INDEX currency_operational_events_tenant_event_time_index ON public.currency_operational_events USING btree (tenant_id, event_type, occurred_at);

CREATE UNIQUE INDEX digest_recipient_sends_unique_recipient_digest_period_index ON public.digest_recipient_sends USING btree (tenant_id, user_id, digest_kind, period_start);

CREATE INDEX digest_recipient_sends_user_id_index ON public.digest_recipient_sends USING btree (user_id);

CREATE UNIQUE INDEX digest_sends_unique_tenant_digest_period_index ON public.digest_sends USING btree (tenant_id, digest_kind, period_start);

CREATE INDEX document_edges_tenant_id_edge_type_index ON public.document_edges USING btree (tenant_id, edge_type);

CREATE UNIQUE INDEX document_edges_tenant_id_id_index ON public.document_edges USING btree (tenant_id, id);

CREATE INDEX document_edges_tenant_id_source_document_type_source_document_i ON public.document_edges USING btree (tenant_id, source_document_type, source_document_id);

CREATE INDEX document_edges_tenant_id_target_document_type_target_document_i ON public.document_edges USING btree (tenant_id, target_document_type, target_document_id);

CREATE UNIQUE INDEX document_edges_unique_edge_index ON public.document_edges USING btree (tenant_id, source_document_id, target_document_id, edge_type);

CREATE INDEX document_lines_document_id_index ON public.document_lines USING btree (document_id);

CREATE INDEX document_lines_line_key_lookup_idx ON public.document_lines USING btree (tenant_id, document_id, version_id, line_key);

CREATE INDEX document_lines_tenant_id_version_id_index ON public.document_lines USING btree (tenant_id, version_id);

CREATE UNIQUE INDEX egress_outbox_destination_idempotency_unique ON public.egress_outbox USING btree (destination, idempotency_key);

CREATE INDEX egress_outbox_status_scheduled_index ON public.egress_outbox USING btree (status, scheduled_at);

CREATE INDEX egress_outbox_tenant_id_destination_external_id_index ON public.egress_outbox USING btree (tenant_id, destination, external_id);

CREATE INDEX egress_outbox_tenant_id_document_id_destination_index ON public.egress_outbox USING btree (tenant_id, document_id, destination);

CREATE INDEX egress_outbox_tenant_id_document_id_external_entity_type_status ON public.egress_outbox USING btree (tenant_id, document_id, external_entity_type, status);

CREATE INDEX egress_outbox_tenant_status_scheduled_index ON public.egress_outbox USING btree (tenant_id, status, scheduled_at);

CREATE UNIQUE INDEX execution_manifests_tenant_composite_hash_index ON public.execution_manifests USING btree (tenant_id, composite_hash);

CREATE INDEX extension_data_data_index ON public.extension_data USING gin (data);

CREATE INDEX extension_data_tenant_id_extension_key_resource_type_index ON public.extension_data USING btree (tenant_id, extension_key, resource_type);

CREATE UNIQUE INDEX extension_data_unique_resource ON public.extension_data USING btree (tenant_id, extension_key, resource_type, resource_id);

CREATE UNIQUE INDEX extension_versions_one_live ON public.extension_versions USING btree (tenant_id, extension_id) WHERE (status = 'live'::public.version_status);

CREATE UNIQUE INDEX extension_versions_tenant_ext_version_unique ON public.extension_versions USING btree (tenant_id, extension_id, version);

CREATE INDEX extensions_tenant_enabled_index ON public.extensions USING btree (tenant_id, enabled);

CREATE UNIQUE INDEX extensions_tenant_extension_key_unique ON public.extensions USING btree (tenant_id, extension_key);

CREATE INDEX finance_accounting_periods_tenant_id_period_start_period_end_in ON public.finance_accounting_periods USING btree (tenant_id, period_start, period_end);

CREATE UNIQUE INDEX finance_accounts_code_unique_index ON public.finance_accounts USING btree (tenant_id, code);

CREATE UNIQUE INDEX finance_accounts_source_identity_index ON public.finance_accounts USING btree (tenant_id, connection_id, source_system, source_id) NULLS NOT DISTINCT;

CREATE UNIQUE INDEX finance_accounts_tenant_id_id_index ON public.finance_accounts USING btree (tenant_id, id);

CREATE INDEX finance_accounts_tenant_id_parent_account_id_index ON public.finance_accounts USING btree (tenant_id, parent_account_id);

CREATE INDEX finance_accounts_tenant_id_sub_type_index ON public.finance_accounts USING btree (tenant_id, sub_type);

CREATE INDEX finance_accounts_tenant_slot_active ON public.finance_accounts USING btree (tenant_id, slot) WHERE (active = true);

CREATE UNIQUE INDEX finance_accounts_tenant_slot_unique_active ON public.finance_accounts USING btree (tenant_id, slot) WHERE ((slot IS NOT NULL) AND (active = true));

CREATE INDEX finance_addresses_country_code_idx ON public.finance_addresses USING btree (country_code);

CREATE UNIQUE INDEX finance_addresses_default_billing_idx ON public.finance_addresses USING btree (tenant_id, addressable_type, addressable_id) WHERE (is_default_billing = true);

CREATE UNIQUE INDEX finance_addresses_default_shipping_idx ON public.finance_addresses USING btree (tenant_id, addressable_type, addressable_id) WHERE (is_default_shipping = true);

CREATE INDEX finance_addresses_entity_idx ON public.finance_addresses USING btree (tenant_id, addressable_type, addressable_id);

CREATE UNIQUE INDEX finance_addresses_source_identity_index ON public.finance_addresses USING btree (tenant_id, addressable_type, addressable_id, source_system, source_id);

CREATE INDEX finance_addresses_state_idx ON public.finance_addresses USING btree (state);

CREATE INDEX finance_adjustments_adjustment_type_index ON public.finance_adjustments USING btree (adjustment_type);

CREATE INDEX finance_adjustments_balance_transaction_id_index ON public.finance_adjustments USING btree (balance_transaction_id);

CREATE INDEX finance_adjustments_payout_id_index ON public.finance_adjustments USING btree (payout_id);

CREATE UNIQUE INDEX finance_adjustments_source_identity_index ON public.finance_adjustments USING btree (tenant_id, connection_id, source_system, source_id);

CREATE INDEX finance_adjustments_tenant_id_index ON public.finance_adjustments USING btree (tenant_id);

CREATE UNIQUE INDEX finance_application_fee_refunds_source_identity_index ON public.finance_application_fee_refunds USING btree (tenant_id, connection_id, source_system, source_id);

CREATE UNIQUE INDEX finance_application_fees_source_identity_index ON public.finance_application_fees USING btree (tenant_id, connection_id, source_system, source_id);

CREATE UNIQUE INDEX finance_bank_accounts_source_identity_index ON public.finance_bank_accounts USING btree (tenant_id, source_system, source_id);

CREATE INDEX finance_bank_accounts_tenant_id_gl_account_id_index ON public.finance_bank_accounts USING btree (tenant_id, gl_account_id);

CREATE INDEX finance_bank_accounts_tenant_id_index ON public.finance_bank_accounts USING btree (tenant_id);

CREATE INDEX finance_bank_reconciliations_bank_account_id_index ON public.finance_bank_reconciliations USING btree (bank_account_id);

CREATE INDEX finance_bank_reconciliations_gl_account_id_index ON public.finance_bank_reconciliations USING btree (gl_account_id);

CREATE INDEX finance_bank_reconciliations_statement_end_date_index ON public.finance_bank_reconciliations USING btree (statement_end_date);

CREATE INDEX finance_bank_reconciliations_status_index ON public.finance_bank_reconciliations USING btree (status);

CREATE INDEX finance_bank_reconciliations_tenant_id_index ON public.finance_bank_reconciliations USING btree (tenant_id);

CREATE INDEX finance_bank_transaction_rules_expense_account_id_index ON public.finance_bank_transaction_rules USING btree (expense_account_id);

CREATE INDEX finance_bank_transaction_rules_income_account_id_index ON public.finance_bank_transaction_rules USING btree (revenue_account_id);

CREATE INDEX finance_bank_transaction_rules_tenant_id_enabled_index ON public.finance_bank_transaction_rules USING btree (tenant_id, enabled);

CREATE INDEX finance_bank_transaction_rules_tenant_id_index ON public.finance_bank_transaction_rules USING btree (tenant_id);

CREATE UNIQUE INDEX finance_bank_transaction_rules_tenant_id_name_index ON public.finance_bank_transaction_rules USING btree (tenant_id, name);

CREATE INDEX finance_bank_transaction_rules_transfer_account_id_index ON public.finance_bank_transaction_rules USING btree (transfer_account_id);

CREATE INDEX finance_bank_transactions_canonical_document_version_id_index ON public.finance_bank_transactions USING btree (canonical_document_version_id);

CREATE INDEX finance_bank_transactions_customer_id_index ON public.finance_bank_transactions USING btree (customer_id);

CREATE INDEX finance_bank_transactions_expense_account_id_index ON public.finance_bank_transactions USING btree (expense_account_id);

CREATE INDEX finance_bank_transactions_income_account_id_index ON public.finance_bank_transactions USING btree (revenue_account_id);

CREATE UNIQUE INDEX finance_bank_transactions_source_identity ON public.finance_bank_transactions USING btree (tenant_id, bank_account_id, source_system, source_id);

CREATE INDEX finance_bank_transactions_tenant_id_bank_account_id_index ON public.finance_bank_transactions USING btree (tenant_id, bank_account_id);

CREATE INDEX finance_bank_transactions_tenant_id_bank_account_id_posted_at_i ON public.finance_bank_transactions USING btree (tenant_id, bank_account_id, posted_at);

CREATE UNIQUE INDEX finance_bank_transactions_tenant_id_id_index ON public.finance_bank_transactions USING btree (tenant_id, id);

CREATE INDEX finance_bank_transactions_tenant_id_index ON public.finance_bank_transactions USING btree (tenant_id);

CREATE INDEX finance_bank_transactions_tenant_id_status_index ON public.finance_bank_transactions USING btree (tenant_id, status);

CREATE INDEX finance_bank_transactions_transfer_account_id_index ON public.finance_bank_transactions USING btree (transfer_account_id);

CREATE INDEX finance_bank_transactions_transfer_pair_id_index ON public.finance_bank_transactions USING btree (transfer_pair_id);

CREATE INDEX finance_bank_transactions_vendor_id_index ON public.finance_bank_transactions USING btree (vendor_id);

CREATE UNIQUE INDEX finance_bank_transfers_source_identity_index ON public.finance_bank_transfers USING btree (tenant_id, connection_id, source_system, source_id) NULLS NOT DISTINCT;

CREATE INDEX finance_bank_transfers_tenant_id_from_account_id_index ON public.finance_bank_transfers USING btree (tenant_id, from_account_id);

CREATE INDEX finance_bank_transfers_tenant_id_status_index ON public.finance_bank_transfers USING btree (tenant_id, status);

CREATE INDEX finance_bank_transfers_tenant_id_to_account_id_index ON public.finance_bank_transfers USING btree (tenant_id, to_account_id);

CREATE INDEX finance_bank_transfers_tenant_id_transfer_date_index ON public.finance_bank_transfers USING btree (tenant_id, transfer_date);

CREATE UNIQUE INDEX finance_bill_payments_source_identity_index ON public.finance_bill_payments USING btree (tenant_id, connection_id, source_system, source_id) NULLS NOT DISTINCT;

CREATE INDEX finance_capital_transactions_balance_transaction_id_index ON public.finance_capital_transactions USING btree (balance_transaction_id);

CREATE INDEX finance_capital_transactions_financing_offer_id_index ON public.finance_capital_transactions USING btree (financing_offer_id);

CREATE INDEX finance_capital_transactions_payout_id_index ON public.finance_capital_transactions USING btree (payout_id);

CREATE UNIQUE INDEX finance_capital_transactions_source_identity_index ON public.finance_capital_transactions USING btree (tenant_id, connection_id, source_system, source_id);

CREATE INDEX finance_capital_transactions_tenant_id_index ON public.finance_capital_transactions USING btree (tenant_id);

CREATE UNIQUE INDEX finance_capital_transactions_tenant_id_source_system_source_id_ ON public.finance_capital_transactions USING btree (tenant_id, source_system, source_id);

CREATE INDEX finance_capital_transactions_transaction_type_index ON public.finance_capital_transactions USING btree (transaction_type);

CREATE UNIQUE INDEX finance_classes_source_identity_index ON public.finance_classes USING btree (tenant_id, connection_id, source_system, source_id);

CREATE INDEX finance_classes_tenant_id_active_index ON public.finance_classes USING btree (tenant_id, active);

CREATE INDEX finance_classes_tenant_id_source_system_index ON public.finance_classes USING btree (tenant_id, source_system);

CREATE INDEX finance_contributions_balance_transaction_id_index ON public.finance_contributions USING btree (balance_transaction_id);

CREATE INDEX finance_contributions_payout_id_index ON public.finance_contributions USING btree (payout_id);

CREATE INDEX finance_contributions_program_index ON public.finance_contributions USING btree (program);

CREATE UNIQUE INDEX finance_contributions_source_identity_index ON public.finance_contributions USING btree (tenant_id, connection_id, source_system, source_id);

CREATE INDEX finance_contributions_tenant_id_index ON public.finance_contributions USING btree (tenant_id);

CREATE INDEX finance_credit_memos_billing_country_code_idx ON public.finance_credit_memos USING btree (billing_country_code);

CREATE INDEX finance_credit_memos_billing_state_idx ON public.finance_credit_memos USING btree (billing_state);

CREATE INDEX finance_credit_memos_customer_index ON public.finance_credit_memos USING btree (tenant_id, customer_id);

CREATE UNIQUE INDEX finance_credit_memos_source_identity_index ON public.finance_credit_memos USING btree (tenant_id, connection_id, source_system, source_id) NULLS NOT DISTINCT;

CREATE UNIQUE INDEX finance_customers_source_identity_index ON public.finance_customers USING btree (tenant_id, connection_id, source_system, source_id);

CREATE UNIQUE INDEX finance_departments_source_identity_index ON public.finance_locations USING btree (tenant_id, connection_id, source_system, source_id);

CREATE INDEX finance_departments_tenant_id_active_index ON public.finance_locations USING btree (tenant_id, active);

CREATE INDEX finance_departments_tenant_id_source_system_index ON public.finance_locations USING btree (tenant_id, source_system);

CREATE UNIQUE INDEX finance_deposits_source_identity_index ON public.finance_deposits USING btree (tenant_id, connection_id, source_system, source_id) NULLS NOT DISTINCT;

CREATE INDEX finance_deposits_tenant_id_deposit_date_index ON public.finance_deposits USING btree (tenant_id, deposit_date);

CREATE INDEX finance_deposits_tenant_id_deposit_to_account_id_index ON public.finance_deposits USING btree (tenant_id, deposit_to_account_id);

CREATE INDEX finance_deposits_tenant_id_status_index ON public.finance_deposits USING btree (tenant_id, status);

CREATE INDEX finance_dimension_definitions_tenant_id_active_index ON public.finance_dimension_definitions USING btree (tenant_id, active);

CREATE UNIQUE INDEX finance_dimension_definitions_tenant_key_idx ON public.finance_dimension_definitions USING btree (tenant_id, key);

CREATE INDEX finance_dimension_values_path_gin_idx ON public.finance_dimension_values USING gin (path);

CREATE UNIQUE INDEX finance_dimension_values_tenant_def_value_idx ON public.finance_dimension_values USING btree (tenant_id, dimension_definition_id, value);

CREATE INDEX finance_dimension_values_tenant_id_dimension_definition_id_acti ON public.finance_dimension_values USING btree (tenant_id, dimension_definition_id, active);

CREATE INDEX finance_dimension_values_tenant_id_parent_id_index ON public.finance_dimension_values USING btree (tenant_id, parent_id);

CREATE INDEX finance_disputes_charge_id_index ON public.finance_disputes USING btree (charge_id);

CREATE INDEX finance_disputes_evidence_due_by_index ON public.finance_disputes USING btree (evidence_due_by);

CREATE INDEX finance_disputes_payment_intent_id_index ON public.finance_disputes USING btree (payment_intent_id);

CREATE UNIQUE INDEX finance_disputes_source_identity_index ON public.finance_disputes USING btree (tenant_id, connection_id, source_system, source_id);

CREATE INDEX finance_disputes_status_index ON public.finance_disputes USING btree (status);

CREATE INDEX finance_disputes_tenant_id_index ON public.finance_disputes USING btree (tenant_id);

CREATE UNIQUE INDEX finance_exchange_rates_provider_quote_index ON public.finance_exchange_rates USING btree (tenant_id, rate_date, from_currency, to_currency, rate_type, source, source_reference);

CREATE INDEX finance_exchange_rates_tenant_id_from_currency_to_currency_rate ON public.finance_exchange_rates USING btree (tenant_id, from_currency, to_currency, rate_type, rate_date);

CREATE INDEX finance_exchange_rates_tenant_id_index ON public.finance_exchange_rates USING btree (tenant_id);

CREATE INDEX finance_expenses_bank_transaction_id_index ON public.finance_expenses USING btree (bank_transaction_id);

CREATE INDEX finance_expenses_expense_account_id_index ON public.finance_expenses USING btree (expense_account_id);

CREATE UNIQUE INDEX finance_expenses_source_identity_index ON public.finance_expenses USING btree (tenant_id, connection_id, source_system, source_id) NULLS NOT DISTINCT;

CREATE INDEX finance_expenses_tenant_id_category_index ON public.finance_expenses USING btree (tenant_id, category);

CREATE INDEX finance_expenses_tenant_id_expense_date_index ON public.finance_expenses USING btree (tenant_id, expense_date);

CREATE INDEX finance_expenses_tenant_id_index ON public.finance_expenses USING btree (tenant_id);

CREATE UNIQUE INDEX finance_fx_revaluation_requests_tenant_command_index ON public.finance_fx_revaluation_requests USING btree (tenant_id, api_client_id, command_key_digest);

CREATE UNIQUE INDEX finance_fx_revaluation_runs_idempotency_key_index ON public.finance_fx_revaluation_runs USING btree (tenant_id, period_end, account_id, exposure_reference, transaction_currency, policy_version);

CREATE UNIQUE INDEX finance_inventory_adjustments_source_identity_index ON public.finance_inventory_adjustments USING btree (tenant_id, connection_id, source_system, source_id);

CREATE UNIQUE INDEX finance_inventory_adjustments_tenant_id_source_system_source_id ON public.finance_inventory_adjustments USING btree (tenant_id, source_system, source_id);

CREATE INDEX finance_invoices_billing_country_code_idx ON public.finance_invoices USING btree (billing_country_code);

CREATE INDEX finance_invoices_billing_state_idx ON public.finance_invoices USING btree (billing_state);

CREATE INDEX finance_invoices_customer_id_index ON public.finance_invoices USING btree (customer_id);

CREATE UNIQUE INDEX finance_invoices_source_identity_index ON public.finance_invoices USING btree (tenant_id, connection_id, source_system, source_id) NULLS NOT DISTINCT;

CREATE INDEX finance_invoices_tenant_id_subscription_id_index ON public.finance_invoices USING btree (tenant_id, subscription_id);

CREATE UNIQUE INDEX finance_item_receipts_source_identity_index ON public.finance_item_receipts USING btree (tenant_id, connection_id, source_system, source_id);

CREATE INDEX finance_items_asset_account_id_index ON public.finance_items USING btree (asset_account_id);

CREATE INDEX finance_items_cogs_account_id_index ON public.finance_items USING btree (cogs_account_id);

CREATE INDEX finance_items_expense_account_id_index ON public.finance_items USING btree (expense_account_id);

CREATE INDEX finance_items_income_account_id_index ON public.finance_items USING btree (revenue_account_id);

CREATE UNIQUE INDEX finance_items_source_identity_index ON public.finance_items USING btree (tenant_id, connection_id, source_system, source_id);

CREATE INDEX finance_items_tenant_id_is_purchased_index ON public.finance_items USING btree (tenant_id, is_purchased);

CREATE INDEX finance_items_tenant_id_is_sold_index ON public.finance_items USING btree (tenant_id, is_sold);

CREATE INDEX finance_items_tenant_id_item_type_index ON public.finance_items USING btree (tenant_id, item_type);

CREATE INDEX finance_items_tenant_id_track_inventory_index ON public.finance_items USING btree (tenant_id, track_inventory);

CREATE INDEX finance_journal_entries_currency_resolution_index ON public.finance_journal_entries USING btree (tenant_id, entry_date, id) INCLUDE (currency_conversion_status, functional_currency) WHERE (status = ANY (ARRAY['posted'::text, 'pending_reversal'::text, 'reversed'::text]));

CREATE INDEX finance_journal_entry_lines_account_id_index ON public.finance_journal_entry_lines USING btree (account_id);

CREATE UNIQUE INDEX finance_payment_methods_source_identity_index ON public.finance_payment_methods USING btree (tenant_id, connection_id, source_system, source_id);

CREATE INDEX finance_payment_methods_tenant_id_active_index ON public.finance_payment_methods USING btree (tenant_id, active);

CREATE INDEX finance_payment_methods_tenant_id_source_system_index ON public.finance_payment_methods USING btree (tenant_id, source_system);

CREATE INDEX finance_payments_balance_transaction_id_index ON public.finance_payments USING btree (balance_transaction_id);

CREATE INDEX finance_payments_settlement_payout_id_index ON public.finance_payments USING btree (settlement_payout_id);

CREATE UNIQUE INDEX finance_payments_source_identity_index ON public.finance_payments USING btree (tenant_id, connection_id, source_system, source_id) NULLS NOT DISTINCT;

CREATE INDEX finance_payments_tenant_id_deposit_account_id_index ON public.finance_payments USING btree (tenant_id, deposit_account_id);

CREATE INDEX finance_payout_reversals_balance_transaction_id_index ON public.finance_payout_reversals USING btree (balance_transaction_id);

CREATE INDEX finance_payout_reversals_original_payout_source_id_index ON public.finance_payout_reversals USING btree (original_payout_source_id);

CREATE INDEX finance_payout_reversals_payout_id_index ON public.finance_payout_reversals USING btree (payout_id);

CREATE INDEX finance_payout_reversals_reversal_type_index ON public.finance_payout_reversals USING btree (reversal_type);

CREATE UNIQUE INDEX finance_payout_reversals_source_identity_index ON public.finance_payout_reversals USING btree (tenant_id, connection_id, source_system, source_id);

CREATE INDEX finance_payout_reversals_tenant_id_index ON public.finance_payout_reversals USING btree (tenant_id);

CREATE UNIQUE INDEX finance_payout_reversals_tenant_id_source_system_source_id_inde ON public.finance_payout_reversals USING btree (tenant_id, source_system, source_id);

CREATE INDEX finance_payouts_balance_transaction_id_index ON public.finance_payouts USING btree (balance_transaction_id);

CREATE INDEX finance_payouts_reconciled_index ON public.finance_payouts USING btree (reconciled);

CREATE UNIQUE INDEX finance_payouts_source_identity_index ON public.finance_payouts USING btree (tenant_id, connection_id, source_system, source_id);

CREATE INDEX finance_payouts_tenant_id_arrival_date_index ON public.finance_payouts USING btree (tenant_id, arrival_date);

CREATE INDEX finance_payouts_tenant_id_status_index ON public.finance_payouts USING btree (tenant_id, status);

CREATE INDEX finance_purchase_orders_billing_country_code_idx ON public.finance_purchase_orders USING btree (billing_country_code);

CREATE INDEX finance_purchase_orders_billing_state_idx ON public.finance_purchase_orders USING btree (billing_state);

CREATE UNIQUE INDEX finance_purchase_orders_source_identity_index ON public.finance_purchase_orders USING btree (tenant_id, connection_id, source_system, source_id);

CREATE INDEX finance_quotes_billing_country_code_idx ON public.finance_quotes USING btree (billing_country_code);

CREATE INDEX finance_quotes_billing_state_idx ON public.finance_quotes USING btree (billing_state);

CREATE UNIQUE INDEX finance_quotes_source_identity_index ON public.finance_quotes USING btree (tenant_id, connection_id, source_system, source_id) NULLS NOT DISTINCT;

CREATE INDEX finance_recurring_templates_tenant_id_index ON public.finance_recurring_templates USING btree (tenant_id);

CREATE INDEX finance_recurring_templates_tenant_id_next_run_at_index ON public.finance_recurring_templates USING btree (tenant_id, next_run_at) WHERE (active = true);

CREATE INDEX finance_refund_receipts_balance_transaction_id_index ON public.finance_refund_receipts USING btree (balance_transaction_id);

CREATE INDEX finance_refund_receipts_billing_country_code_idx ON public.finance_refund_receipts USING btree (billing_country_code);

CREATE INDEX finance_refund_receipts_billing_state_idx ON public.finance_refund_receipts USING btree (billing_state);

CREATE UNIQUE INDEX finance_refund_receipts_source_identity_index ON public.finance_refund_receipts USING btree (tenant_id, connection_id, source_system, source_id);

CREATE INDEX finance_reserve_transactions_balance_transaction_id_index ON public.finance_reserve_transactions USING btree (balance_transaction_id);

CREATE INDEX finance_reserve_transactions_payout_id_index ON public.finance_reserve_transactions USING btree (payout_id);

CREATE INDEX finance_reserve_transactions_reserve_type_index ON public.finance_reserve_transactions USING btree (reserve_type);

CREATE UNIQUE INDEX finance_reserve_transactions_source_identity_index ON public.finance_reserve_transactions USING btree (tenant_id, connection_id, source_system, source_id);

CREATE INDEX finance_reserve_transactions_tenant_id_index ON public.finance_reserve_transactions USING btree (tenant_id);

CREATE UNIQUE INDEX finance_reserve_transactions_tenant_id_source_system_source_id_ ON public.finance_reserve_transactions USING btree (tenant_id, source_system, source_id);

CREATE UNIQUE INDEX finance_sales_orders_source_identity_index ON public.finance_sales_orders USING btree (tenant_id, connection_id, source_system, source_id) NULLS NOT DISTINCT;

CREATE INDEX finance_sales_receipts_billing_country_code_idx ON public.finance_sales_receipts USING btree (billing_country_code);

CREATE INDEX finance_sales_receipts_billing_state_idx ON public.finance_sales_receipts USING btree (billing_state);

CREATE UNIQUE INDEX finance_sales_receipts_source_identity_index ON public.finance_sales_receipts USING btree (tenant_id, connection_id, source_system, source_id) NULLS NOT DISTINCT;

CREATE INDEX finance_stripe_fees_balance_transaction_id_index ON public.finance_stripe_fees USING btree (balance_transaction_id);

CREATE INDEX finance_stripe_fees_fee_type_index ON public.finance_stripe_fees USING btree (fee_type);

CREATE INDEX finance_stripe_fees_payout_id_index ON public.finance_stripe_fees USING btree (payout_id);

CREATE UNIQUE INDEX finance_stripe_fees_source_identity_index ON public.finance_stripe_fees USING btree (tenant_id, connection_id, source_system, source_id);

CREATE INDEX finance_stripe_fees_tenant_id_index ON public.finance_stripe_fees USING btree (tenant_id);

CREATE INDEX finance_topups_balance_transaction_id_index ON public.finance_topups USING btree (balance_transaction_id);

CREATE INDEX finance_topups_payout_id_index ON public.finance_topups USING btree (payout_id);

CREATE UNIQUE INDEX finance_topups_source_identity_index ON public.finance_topups USING btree (tenant_id, connection_id, source_system, source_id);

CREATE INDEX finance_topups_status_index ON public.finance_topups USING btree (status);

CREATE INDEX finance_topups_tenant_id_index ON public.finance_topups USING btree (tenant_id);

CREATE UNIQUE INDEX finance_transfers_source_identity_index ON public.finance_transfers USING btree (tenant_id, connection_id, source_system, source_id);

CREATE INDEX finance_vendor_bills_billing_country_code_idx ON public.finance_vendor_bills USING btree (billing_country_code);

CREATE INDEX finance_vendor_bills_billing_state_idx ON public.finance_vendor_bills USING btree (billing_state);

CREATE UNIQUE INDEX finance_vendor_bills_source_identity_index ON public.finance_vendor_bills USING btree (tenant_id, connection_id, source_system, source_id) NULLS NOT DISTINCT;

CREATE INDEX finance_vendor_credits_billing_country_code_idx ON public.finance_vendor_credits USING btree (billing_country_code);

CREATE INDEX finance_vendor_credits_billing_state_idx ON public.finance_vendor_credits USING btree (billing_state);

CREATE UNIQUE INDEX finance_vendor_credits_source_identity_index ON public.finance_vendor_credits USING btree (tenant_id, connection_id, source_system, source_id) NULLS NOT DISTINCT;

CREATE UNIQUE INDEX finance_vendors_source_identity_index ON public.finance_vendors USING btree (tenant_id, connection_id, source_system, source_id);

CREATE INDEX idx_audit_logs_action ON public.audit_logs USING btree (tenant_id, action, inserted_at);

COMMENT ON INDEX public.idx_audit_logs_action IS 'Filter by action type';

CREATE INDEX idx_audit_logs_actor ON public.audit_logs USING btree (tenant_id, actor_id, inserted_at);

COMMENT ON INDEX public.idx_audit_logs_actor IS 'Filter by actor';

CREATE INDEX idx_audit_logs_resource ON public.audit_logs USING btree (tenant_id, resource_type, resource_id, inserted_at);

COMMENT ON INDEX public.idx_audit_logs_resource IS 'Record-level activity tab: events for a specific resource';

CREATE INDEX idx_audit_logs_tenant_time ON public.audit_logs USING btree (tenant_id, inserted_at);

COMMENT ON INDEX public.idx_audit_logs_tenant_time IS 'Primary listing query: all events for a tenant, newest first';

CREATE INDEX import_jobs_expired_execution_index ON public.import_jobs USING btree (tenant_id, execution_expires_at) WHERE (status = 'running'::text);

CREATE INDEX import_jobs_next_run_at_index ON public.import_jobs USING btree (next_run_at) WHERE ((status = 'pending'::text) AND (schedule IS NOT NULL));

CREATE INDEX import_jobs_tenant_id_connector_connection_id_stream_index ON public.import_jobs USING btree (tenant_id, connector, connection_id, stream);

CREATE INDEX import_jobs_tenant_id_index ON public.import_jobs USING btree (tenant_id);

CREATE INDEX import_jobs_tenant_id_status_index ON public.import_jobs USING btree (tenant_id, status);

CREATE INDEX inbox_tasks_tenant_id_source_type_source_id_index ON public.inbox_tasks USING btree (tenant_id, source_type, source_id);

CREATE INDEX inbox_tasks_tenant_id_status_priority_inserted_at_index ON public.inbox_tasks USING btree (tenant_id, status, priority, inserted_at);

CREATE INDEX inbox_tasks_tenant_id_status_snoozed_until_index ON public.inbox_tasks USING btree (tenant_id, status, snoozed_until) WHERE (status = 'snoozed'::text);

CREATE INDEX journal_entries_approval_set_id_index ON public.finance_journal_entries USING btree (approval_set_id) WHERE (approval_set_id IS NOT NULL);

CREATE UNIQUE INDEX journal_entries_one_active_per_document ON public.finance_journal_entries USING btree (canonical_document_id, policy_id, tenant_id) WHERE ((status = ANY (ARRAY['draft'::text, 'posted'::text])) AND (reverses_entry_id IS NULL));

CREATE UNIQUE INDEX journal_entries_one_active_reversal ON public.finance_journal_entries USING btree (tenant_id, reverses_entry_id) WHERE ((reverses_entry_id IS NOT NULL) AND (status = ANY (ARRAY['draft'::text, 'posted'::text, 'pending_reversal'::text])));

CREATE INDEX journal_entries_tenant_id_entry_date_index ON public.finance_journal_entries USING btree (tenant_id, entry_date);

CREATE INDEX journal_entries_tenant_id_status_index ON public.finance_journal_entries USING btree (tenant_id, status);

CREATE INDEX journal_entry_lines_tenant_id_journal_entry_id_index ON public.finance_journal_entry_lines USING btree (tenant_id, journal_entry_id);

CREATE UNIQUE INDEX ledger_incident_transitions_incident_sequence_index ON public.ledger_incident_transitions USING btree (tenant_id, ledger_incident_id, sequence);

CREATE UNIQUE INDEX ledger_incident_transitions_tenant_event_index ON public.ledger_incident_transitions USING btree (tenant_id, event_id);

CREATE UNIQUE INDEX ledger_incidents_tenant_incident_id_index ON public.ledger_incidents USING btree (tenant_id, id);

CREATE UNIQUE INDEX ledger_incidents_tenant_request_index ON public.ledger_incidents USING btree (tenant_id, request_id);

CREATE UNIQUE INDEX ledger_incidents_tenant_selected_group_index ON public.ledger_incidents USING btree (tenant_id, selected_mutation_group_id);

CREATE UNIQUE INDEX ledger_mutation_groups_tenant_id_id_index ON public.ledger_mutation_groups USING btree (tenant_id, id);

CREATE UNIQUE INDEX ledger_mutation_groups_tenant_idempotency_index ON public.ledger_mutation_groups USING btree (tenant_id, idempotency_scope, idempotency_key_hash);

CREATE UNIQUE INDEX notification_event_deduplications_key_index ON public.notification_event_deduplications USING btree (tenant_id, dedup_key);

CREATE UNIQUE INDEX notification_preferences_unique_user_category_index ON public.notification_preferences USING btree (tenant_id, user_id, category);

CREATE INDEX notifications_tenant_id_inserted_at_index ON public.notifications USING btree (tenant_id, inserted_at);

CREATE INDEX notifications_tenant_id_user_id_read_at_index ON public.notifications USING btree (tenant_id, user_id, read_at);

CREATE INDEX outbound_webhook_deliveries_endpoint_id_index ON public.outbound_webhook_deliveries USING btree (endpoint_id);

CREATE UNIQUE INDEX outbound_webhook_deliveries_event_index ON public.outbound_webhook_deliveries USING btree (tenant_id, endpoint_id, event_id);

CREATE INDEX outbound_webhook_deliveries_tenant_id_status_index ON public.outbound_webhook_deliveries USING btree (tenant_id, status);

CREATE INDEX outbound_webhook_endpoints_tenant_id_status_index ON public.outbound_webhook_endpoints USING btree (tenant_id, status);

CREATE UNIQUE INDEX payment_link_checkout_sessions_delivery_event_id_index ON public.payment_link_checkout_sessions USING btree (delivery_event_id);

CREATE INDEX payment_link_checkout_sessions_tenant_id_invoice_id_index ON public.payment_link_checkout_sessions USING btree (tenant_id, invoice_id);

CREATE UNIQUE INDEX payment_link_checkout_sessions_tenant_id_provider_checkout_sess ON public.payment_link_checkout_sessions USING btree (tenant_id, provider, checkout_session_id);

CREATE UNIQUE INDEX policy_runs_one_active_per_document ON public.policy_runs USING btree (canonical_document_id, policy_id, tenant_id) WHERE (status <> ALL (ARRAY['reversed'::text, 'superseded'::text, 'failed'::text, 'pending_reversal'::text]));

CREATE INDEX policy_runs_tenant_status_index ON public.policy_runs USING btree (tenant_id, status);

CREATE UNIQUE INDEX processed_webhook_events_event_id_index ON public.processed_webhook_events USING btree (event_id);

CREATE UNIQUE INDEX quarantine_records_active_payload_hash_index ON public.quarantine_records USING btree (tenant_id, workflow, reason, payload_hash) WHERE ((status IN ('open', 'investigating')) AND (payload_hash IS NOT NULL));

CREATE INDEX quarantine_records_import_job_id_index ON public.quarantine_records USING btree (import_job_id);

CREATE INDEX quarantine_records_resolved_at_index ON public.quarantine_records USING btree (resolved_at);

CREATE INDEX quarantine_records_tenant_id_index ON public.quarantine_records USING btree (tenant_id);

CREATE INDEX quarantine_records_workflow_status_index ON public.quarantine_records USING btree (workflow, status);

CREATE INDEX realtime_import_dedup_expires_at_index ON public.realtime_import_dedup USING btree (expires_at);

CREATE UNIQUE INDEX realtime_import_dedup_tenant_key_unique ON public.realtime_import_dedup USING btree (tenant_id, key);

CREATE INDEX saved_views_tenant_id_index ON public.saved_views USING btree (tenant_id);

CREATE INDEX saved_views_tenant_id_scope_index ON public.saved_views USING btree (tenant_id, scope);

CREATE INDEX saved_views_tenant_id_scope_is_default_index ON public.saved_views USING btree (tenant_id, scope, is_default);

CREATE UNIQUE INDEX saved_views_unique_name_per_scope_idx ON public.saved_views USING btree (tenant_id, scope, name);

CREATE INDEX setup_progress_status_index ON public.setup_progress USING btree (status);

CREATE UNIQUE INDEX setup_progress_step_key_index ON public.setup_progress USING btree (step_key);

CREATE INDEX setup_progress_step_number_index ON public.setup_progress USING btree (step_number);

CREATE INDEX source_payloads_tenant_source_event_index ON public.source_payloads USING btree (tenant_id, source_system, source_event_id);

CREATE INDEX source_payloads_tenant_source_index ON public.source_payloads USING btree (tenant_id, source_system);

CREATE UNIQUE INDEX source_payloads_version_id_unique ON public.source_payloads USING btree (version_id);

CREATE INDEX tenant_connections_health_status_index ON public.tenant_connections USING btree (health_status);

CREATE INDEX tenant_connections_secret_ref_index ON public.tenant_connections USING btree (secret_ref);

CREATE UNIQUE INDEX tenant_connections_tenant_connector_connection_unique ON public.tenant_connections USING btree (tenant_id, connector, connection_id);

CREATE INDEX tenant_connections_tenant_connector_index ON public.tenant_connections USING btree (tenant_id, connector);

CREATE INDEX tenant_connections_tenant_enabled_index ON public.tenant_connections USING btree (tenant_id, enabled);

CREATE INDEX tenant_connections_tenant_id_health_status_index ON public.tenant_connections USING btree (tenant_id, health_status);

CREATE UNIQUE INDEX tenant_connections_tenant_id_id_index ON public.tenant_connections USING btree (tenant_id, id);

CREATE UNIQUE INDEX tenant_destinations_unique_destination_per_tenant_index ON public.tenant_destinations USING btree (tenant_id, destination_type);

CREATE UNIQUE INDEX tenant_features_flag_key_tenant_id_index ON public.tenant_features USING btree (flag_key, tenant_id);

CREATE UNIQUE INDEX tenant_secrets_active_extension_name_index ON public.tenant_secrets USING btree (tenant_id, ref, name) WHERE ((revoked_at IS NULL) AND (connector ~~ 'extension:%'::text));

CREATE INDEX tenant_secrets_ref_name_index ON public.tenant_secrets USING btree (ref, name);

CREATE INDEX tenant_secrets_revoked_at_index ON public.tenant_secrets USING btree (revoked_at);

CREATE INDEX tenant_secrets_tenant_connector_name_index ON public.tenant_secrets USING btree (tenant_id, connector, name);

CREATE INDEX tenant_secrets_tenant_ref_index ON public.tenant_secrets USING btree (tenant_id, ref);

CREATE INDEX tenant_sync_cursors_tenant_connector_connection_index ON public.tenant_sync_cursors USING btree (tenant_id, connector, connection_id);

CREATE UNIQUE INDEX tenant_sync_cursors_tenant_connector_connection_stream_unique ON public.tenant_sync_cursors USING btree (tenant_id, connector, connection_id, stream);

CREATE UNIQUE INDEX tenant_users_pending_invite_index ON public.tenant_users USING btree (tenant_id, invited_email) WHERE (invite_status = 'pending'::text);

CREATE UNIQUE INDEX tenant_users_stytch_member_id_unique_index ON public.tenant_users USING btree (stytch_member_id) WHERE (stytch_member_id IS NOT NULL);

CREATE INDEX tenant_users_tenant_id_index ON public.tenant_users USING btree (tenant_id);

CREATE UNIQUE INDEX tenant_users_unique_user_tenant_index ON public.tenant_users USING btree (tenant_id, user_id) WHERE (user_id IS NOT NULL);

CREATE INDEX tenants_onboarding_step_index ON public.tenants USING btree (onboarding_step);

CREATE UNIQUE INDEX tenants_slug_index ON public.tenants USING btree (slug);

CREATE UNIQUE INDEX tenants_stytch_organization_id_index ON public.tenants USING btree (stytch_organization_id) WHERE (stytch_organization_id IS NOT NULL);

CREATE INDEX uploads_tenant_id_index ON public.uploads USING btree (tenant_id);

CREATE INDEX uploads_tenant_id_inserted_at_index ON public.uploads USING btree (tenant_id, inserted_at);

CREATE INDEX uploads_tenant_id_status_index ON public.uploads USING btree (tenant_id, status);

CREATE UNIQUE INDEX user_auth_tokens_token_context_index ON public.user_auth_tokens USING btree (token, context);

CREATE INDEX user_auth_tokens_user_id_index ON public.user_auth_tokens USING btree (user_id);

CREATE INDEX users_default_tenant_id_index ON public.users USING btree (default_tenant_id);

CREATE UNIQUE INDEX users_email_index ON public.users USING btree (email);

CREATE INDEX users_is_system_admin_index ON public.users USING btree (is_system_admin) WHERE (is_system_admin = true);

CREATE INDEX workflow_executions_tenant_id_index ON public.workflow_executions USING btree (tenant_id);

CREATE INDEX workflow_executions_workflow_step_index ON public.workflow_executions USING btree (workflow, step);
END
$baseline$;
