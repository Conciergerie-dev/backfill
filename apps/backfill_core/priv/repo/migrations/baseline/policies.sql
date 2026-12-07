-- Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

DO $baseline$
BEGIN
ALTER TABLE ONLY public.accounting_policies FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.api_clients FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.api_idempotency_records FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.applied_policy_voids FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.assistant_conversations FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.assistant_messages FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.assistant_proposals FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.attachments FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.audit_logs FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.bank_transaction_legacy_baselines FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.bank_transaction_mutation_attempts FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.bank_transaction_successor_attempts FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.batch_import_dedup FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.canonical_mutations FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.canonical_versions FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.connector_connections FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.connector_containment_transitions FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.connector_extensions FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.currency_operational_events FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.digest_recipient_sends FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.digest_sends FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.document_edges FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.document_lines FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.egress_outbox FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.execution_manifests FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.extension_data FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.extension_versions FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.extensions FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_accounting_periods FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_accounts FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_addresses FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_adjustments FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_application_fee_refunds FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_application_fees FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_bank_accounts FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_bank_reconciliations FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_bank_transaction_rules FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_bank_transactions FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_bank_transfers FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_bill_payments FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_capital_transactions FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_classes FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_contributions FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_credit_memos FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_customers FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_deposits FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_dimension_definitions FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_dimension_values FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_disputes FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_exchange_rates FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_expenses FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_fx_revaluation_requests FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_fx_revaluation_runs FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_inventory_adjustments FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_invoices FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_item_receipts FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_items FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_journal_entries FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_journal_entry_lines FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_locations FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_payment_methods FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_payments FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_payout_reversals FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_payouts FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_purchase_orders FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_quotes FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_recurring_templates FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_refund_receipts FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_reserve_transactions FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_sales_orders FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_sales_receipts FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_stripe_fees FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_topups FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_transfers FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_vendor_bills FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_vendor_credits FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.finance_vendors FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.import_jobs FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.inbox_tasks FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.ledger_incident_transitions FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.ledger_incidents FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.ledger_mutation_groups FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.notification_event_deduplications FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.notification_preferences FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.notifications FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.outbound_webhook_deliveries FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.outbound_webhook_endpoints FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.payment_link_checkout_sessions FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.policy_runs FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.quarantine_records FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.realtime_import_dedup FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.saved_views FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.source_payloads FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.tenant_connections FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.tenant_deletion_manifests FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.tenant_destinations FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.tenant_features FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.tenant_secrets FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.tenant_sync_cursors FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.tenant_users FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.tenants FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.uploads FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.workflow_executions FORCE ROW LEVEL SECURITY;

ALTER TABLE public.accounting_policies ENABLE ROW LEVEL SECURITY;

CREATE POLICY accounting_policy_templates_read ON public.accounting_policies FOR SELECT USING (((tenant_id IS NULL) AND (is_template = true) AND ((policy_type)::text = 'template'::text)));

ALTER TABLE public.api_clients ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.api_idempotency_records ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.applied_policy_voids ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.assistant_conversations ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.assistant_messages ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.assistant_proposals ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.attachments ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.bank_transaction_legacy_baselines ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.bank_transaction_mutation_attempts ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.bank_transaction_successor_attempts ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.batch_import_dedup ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.canonical_mutations ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.canonical_versions ENABLE ROW LEVEL SECURITY;

CREATE POLICY cleanup_lookup ON public.tenant_deletion_manifests FOR SELECT USING ((current_setting('app.cross_tenant_lookup'::text, true) = 'true'::text));

ALTER TABLE public.connector_connections ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.connector_containment_transitions ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.connector_extensions ENABLE ROW LEVEL SECURITY;

CREATE POLICY cross_tenant_lookup ON public.api_clients FOR SELECT USING ((current_setting('app.cross_tenant_lookup'::text, true) = 'true'::text));

CREATE POLICY cross_tenant_lookup ON public.notifications FOR SELECT USING ((current_setting('app.cross_tenant_lookup'::text, true) = 'true'::text));

CREATE POLICY cross_tenant_lookup ON public.tenant_connections FOR SELECT USING ((current_setting('app.cross_tenant_lookup'::text, true) = 'true'::text));

CREATE POLICY cross_tenant_lookup ON public.tenant_users FOR SELECT USING ((current_setting('app.cross_tenant_lookup'::text, true) = 'true'::text));

CREATE POLICY cross_tenant_lookup ON public.tenants FOR SELECT USING ((current_setting('app.cross_tenant_lookup'::text, true) = 'true'::text));

ALTER TABLE public.currency_operational_events ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.digest_recipient_sends ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.digest_sends ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.document_edges ENABLE ROW LEVEL SECURITY;

CREATE POLICY document_edges_tenant_isolation ON public.document_edges USING ((tenant_id = (current_setting('app.current_tenant_id'::text, true))::uuid));

ALTER TABLE public.document_lines ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.egress_outbox ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.execution_manifests ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.extension_data ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.extension_versions ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.extensions ENABLE ROW LEVEL SECURITY;

CREATE POLICY extensions_tenant_isolation ON public.extensions USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

ALTER TABLE public.finance_accounting_periods ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_accounts ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_addresses ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_adjustments ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_application_fee_refunds ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_application_fees ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_bank_accounts ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_bank_reconciliations ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_bank_transaction_rules ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_bank_transactions ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_bank_transfers ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_bill_payments ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_capital_transactions ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_classes ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_contributions ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_credit_memos ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_customers ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_deposits ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_dimension_definitions ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_dimension_values ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_disputes ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_exchange_rates ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_expenses ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_fx_revaluation_requests ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_fx_revaluation_runs ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_inventory_adjustments ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_invoices ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_item_receipts ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_items ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_journal_entries ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_journal_entry_lines ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_locations ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_payment_methods ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_payments ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_payout_reversals ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_payouts ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_purchase_orders ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_quotes ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_recurring_templates ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_refund_receipts ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_reserve_transactions ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_sales_orders ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_sales_receipts ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_stripe_fees ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_topups ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_transfers ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_vendor_bills ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_vendor_credits ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.finance_vendors ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.import_jobs ENABLE ROW LEVEL SECURITY;

CREATE POLICY import_jobs_tenant_isolation ON public.import_jobs USING ((tenant_id = (current_setting('app.current_tenant_id'::text, true))::uuid));

ALTER TABLE public.inbox_tasks ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.ledger_incident_transitions ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.ledger_incidents ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.ledger_mutation_groups ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.notification_event_deduplications ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.notification_preferences ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.notifications ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.outbound_webhook_deliveries ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.outbound_webhook_endpoints ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.payment_link_checkout_sessions ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.policy_runs ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.quarantine_records ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.realtime_import_dedup ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.saved_views ENABLE ROW LEVEL SECURITY;

CREATE POLICY saved_views_tenant_isolation ON public.saved_views USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

ALTER TABLE public.source_payloads ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.tenant_connections ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.tenant_deletion_manifests ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.tenant_destinations ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.tenant_features ENABLE ROW LEVEL SECURITY;

CREATE POLICY tenant_isolation ON public.accounting_policies USING (((tenant_id IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((tenant_id IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.api_clients USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.api_idempotency_records USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.applied_policy_voids USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.assistant_conversations USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.assistant_messages USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.assistant_proposals USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.attachments USING (((current_setting('app.current_tenant'::text, true) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((current_setting('app.current_tenant'::text, true) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.audit_logs USING ((tenant_id = (current_setting('app.current_tenant'::text))::uuid));

CREATE POLICY tenant_isolation ON public.bank_transaction_legacy_baselines USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.bank_transaction_mutation_attempts USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.bank_transaction_successor_attempts USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.batch_import_dedup USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.canonical_mutations USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.canonical_versions USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.connector_connections USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.connector_containment_transitions USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.connector_extensions USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.currency_operational_events USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.digest_recipient_sends USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.digest_sends USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.document_edges USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.document_lines USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.egress_outbox USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.execution_manifests USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.extension_data USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.extension_versions USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.extensions USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_accounting_periods USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_accounts USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_addresses USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_adjustments USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_application_fee_refunds USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_application_fees USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_bank_accounts USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_bank_reconciliations USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_bank_transaction_rules USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_bank_transactions USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_bank_transfers USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_bill_payments USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_capital_transactions USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_classes USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_contributions USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_credit_memos USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_customers USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_deposits USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_dimension_definitions USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_dimension_values USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_disputes USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_exchange_rates USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_expenses USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_fx_revaluation_requests USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_fx_revaluation_runs USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_inventory_adjustments USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_invoices USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_item_receipts USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_items USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_journal_entries USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_journal_entry_lines USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_locations USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_payment_methods USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_payments USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_payout_reversals USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_payouts USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_purchase_orders USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_quotes USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_recurring_templates USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_refund_receipts USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_reserve_transactions USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_sales_orders USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_sales_receipts USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_stripe_fees USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_topups USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_transfers USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.finance_vendor_bills USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_vendor_credits USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.finance_vendors USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.import_jobs USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.inbox_tasks USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.ledger_incident_transitions USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.ledger_incidents USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.ledger_mutation_groups USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.notification_event_deduplications USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.notification_preferences USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.notifications USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.outbound_webhook_deliveries USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.outbound_webhook_endpoints USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.payment_link_checkout_sessions USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.policy_runs USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.quarantine_records USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.realtime_import_dedup USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.saved_views USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.source_payloads USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.tenant_connections USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.tenant_deletion_manifests USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.tenant_destinations USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.tenant_features USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.tenant_secrets USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.tenant_sync_cursors USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.tenant_users USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.tenants USING (((id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation ON public.uploads USING (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true)))) WITH CHECK (((NULLIF(current_setting('app.current_tenant'::text, true), ''::text) IS NOT NULL) AND ((tenant_id)::text = current_setting('app.current_tenant'::text, true))));

CREATE POLICY tenant_isolation ON public.workflow_executions USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true))) WITH CHECK (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation_bank_accounts ON public.finance_bank_accounts USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

CREATE POLICY tenant_isolation_bank_transactions ON public.finance_bank_transactions USING (((tenant_id)::text = current_setting('app.current_tenant'::text, true)));

ALTER TABLE public.tenant_secrets ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.tenant_sync_cursors ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.tenant_users ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.tenants ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.uploads ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.workflow_executions ENABLE ROW LEVEL SECURITY;
END
$baseline$;
