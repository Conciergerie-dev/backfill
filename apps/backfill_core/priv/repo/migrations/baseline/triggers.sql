-- Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

DO $baseline$
BEGIN
CREATE TRIGGER check_canonical_version_immutable BEFORE UPDATE ON public.canonical_versions FOR EACH ROW EXECUTE FUNCTION public.check_canonical_version_immutable_fields();

CREATE TRIGGER check_quarantine_record_immutable BEFORE UPDATE ON public.quarantine_records FOR EACH ROW EXECUTE FUNCTION public.check_quarantine_record_immutable_fields();

CREATE TRIGGER check_workflow_execution_immutable BEFORE UPDATE ON public.workflow_executions FOR EACH ROW EXECUTE FUNCTION public.check_workflow_execution_immutable_fields();

CREATE TRIGGER connector_connections_containment_guard BEFORE UPDATE ON public.connector_connections FOR EACH ROW EXECUTE FUNCTION public.guard_connector_containment_transition();

CREATE TRIGGER connector_containment_transitions_reject_delete BEFORE DELETE ON public.connector_containment_transitions FOR EACH ROW EXECUTE FUNCTION public.prevent_delete_unless_cascade();

CREATE TRIGGER connector_containment_transitions_reject_update BEFORE UPDATE ON public.connector_containment_transitions FOR EACH ROW EXECUTE FUNCTION public.prevent_mutation_provenance_update();

CREATE TRIGGER ledger_incident_transitions_reject_delete BEFORE DELETE ON public.ledger_incident_transitions FOR EACH ROW EXECUTE FUNCTION public.prevent_delete_unless_cascade();

CREATE TRIGGER ledger_incident_transitions_reject_update BEFORE UPDATE ON public.ledger_incident_transitions FOR EACH ROW EXECUTE FUNCTION public.prevent_mutation_provenance_update();

CREATE TRIGGER ledger_incidents_immutable_origin BEFORE UPDATE ON public.ledger_incidents FOR EACH ROW EXECUTE FUNCTION public.preserve_ledger_incident_origin();

CREATE TRIGGER ledger_incidents_reject_delete BEFORE DELETE ON public.ledger_incidents FOR EACH ROW EXECUTE FUNCTION public.prevent_delete_unless_cascade();

CREATE TRIGGER prevent_audit_logs_delete BEFORE DELETE ON public.audit_logs FOR EACH ROW EXECUTE FUNCTION public.prevent_delete_unless_cascade();

CREATE TRIGGER prevent_audit_logs_update BEFORE UPDATE ON public.audit_logs FOR EACH ROW EXECUTE FUNCTION public.prevent_audit_log_update();

CREATE TRIGGER prevent_bank_transaction_legacy_baseline_delete BEFORE DELETE ON public.bank_transaction_legacy_baselines FOR EACH ROW EXECUTE FUNCTION public.prevent_delete_unless_cascade();

CREATE TRIGGER prevent_bank_transaction_legacy_baseline_update BEFORE UPDATE ON public.bank_transaction_legacy_baselines FOR EACH ROW EXECUTE FUNCTION public.prevent_mutation_provenance_update();

CREATE TRIGGER prevent_bank_transaction_mutation_attempt_delete BEFORE DELETE ON public.bank_transaction_mutation_attempts FOR EACH ROW EXECUTE FUNCTION public.prevent_delete_unless_cascade();

CREATE TRIGGER prevent_bank_transaction_mutation_attempt_update BEFORE UPDATE ON public.bank_transaction_mutation_attempts FOR EACH ROW EXECUTE FUNCTION public.prevent_bank_transaction_mutation_attempt_update();

CREATE TRIGGER prevent_bank_transaction_successor_attempt_delete BEFORE DELETE ON public.bank_transaction_successor_attempts FOR EACH ROW EXECUTE FUNCTION public.prevent_delete_unless_cascade();

CREATE TRIGGER prevent_bank_transaction_successor_attempt_update BEFORE UPDATE ON public.bank_transaction_successor_attempts FOR EACH ROW EXECUTE FUNCTION public.prevent_mutation_provenance_update();

CREATE TRIGGER prevent_canonical_mutation_delete BEFORE DELETE ON public.canonical_mutations FOR EACH ROW EXECUTE FUNCTION public.prevent_delete_unless_cascade();

CREATE TRIGGER prevent_canonical_mutation_update BEFORE UPDATE ON public.canonical_mutations FOR EACH ROW EXECUTE FUNCTION public.prevent_mutation_provenance_update();

CREATE TRIGGER prevent_canonical_versions_delete BEFORE DELETE ON public.canonical_versions FOR EACH ROW EXECUTE FUNCTION public.prevent_delete_unless_cascade();

CREATE TRIGGER prevent_ledger_mutation_group_delete BEFORE DELETE ON public.ledger_mutation_groups FOR EACH ROW EXECUTE FUNCTION public.prevent_delete_unless_cascade();

CREATE TRIGGER prevent_quarantine_records_delete BEFORE DELETE ON public.quarantine_records FOR EACH ROW EXECUTE FUNCTION public.prevent_delete_unless_cascade();

CREATE TRIGGER prevent_workflow_executions_delete BEFORE DELETE ON public.workflow_executions FOR EACH ROW EXECUTE FUNCTION public.prevent_delete_unless_cascade();

CREATE TRIGGER protect_canonical_version_mutation_identity BEFORE UPDATE ON public.canonical_versions FOR EACH ROW EXECUTE FUNCTION public.protect_canonical_version_mutation_identity();

CREATE TRIGGER protect_companion_posted_bank_transaction BEFORE UPDATE ON public.finance_bank_transactions FOR EACH ROW EXECUTE FUNCTION public.protect_companion_posted_bank_transaction();

CREATE TRIGGER protect_ledger_mutation_group_update BEFORE UPDATE ON public.ledger_mutation_groups FOR EACH ROW EXECUTE FUNCTION public.protect_ledger_mutation_group_update();

CREATE TRIGGER require_open_mutation_group BEFORE INSERT ON public.canonical_mutations FOR EACH ROW EXECUTE FUNCTION public.require_open_mutation_group();

CREATE CONSTRAINT TRIGGER verify_canonical_mutation_document_types AFTER INSERT ON public.canonical_mutations DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.verify_canonical_mutation_document_types();

CREATE CONSTRAINT TRIGGER verify_canonical_mutation_version_link AFTER INSERT ON public.canonical_mutations DEFERRABLE INITIALLY DEFERRED FOR EACH ROW WHEN ((new.result_version_id IS NOT NULL)) EXECUTE FUNCTION public.verify_canonical_mutation_version_link();

CREATE CONSTRAINT TRIGGER verify_canonical_version_mutation_link AFTER INSERT OR UPDATE OF mutation_id ON public.canonical_versions DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.verify_canonical_version_mutation_link();
END
$baseline$;
