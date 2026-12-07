-- Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

-- Immutable synthetic fixture for production-shaped upgrade rehearsal.
-- Do not rewrite this file after a released migration references its checksum;
-- add a new fixture version instead.

INSERT INTO tenants (
  id, name, slug, inserted_at, updated_at, posting_mode,
  fiscal_year_start_month, onboarding_step, country, subscription_status,
  mcp_enabled, approval_settings, nav_visibility, dimension_settings,
  calculation_settings, closing_date_enforcement, dashboard_config, timezone,
  digest_settings, bank_connection_skipped, opening_balances_skipped,
  legal_address_same_as_business
) VALUES (
  '00000000-0000-0000-0000-00000000a001',
  'Synthetic Legacy Upgrade Company',
  'migration-rehearsal-legacy',
  '2025-01-01T00:00:00Z', '2025-01-01T00:00:00Z', 'auto_post',
  1, 'complete', 'US', 'trialing', false, '{}'::jsonb, '{}'::jsonb,
  '{}'::jsonb, '{}'::jsonb, 'hard_block', '{}'::jsonb, 'UTC', '{}'::jsonb,
  true, true, true
);

INSERT INTO finance_accounts (
  id, tenant_id, source_system, source_id, name, code, type, active, metadata,
  inserted_at, updated_at
) VALUES (
  '00000000-0000-0000-0000-00000000a002',
  '00000000-0000-0000-0000-00000000a001',
  'synthetic_legacy', 'provider-account-without-code', 'Uncoded Cash', NULL,
  'asset', true, '{}'::jsonb, '2025-01-01T00:00:00Z', '2025-01-01T00:00:00Z'
);

INSERT INTO canonical_versions (
  id, tenant_id, document_id, document_type, status, currency, total_amount,
  document_date, recorded_at, payload_hash, payload, latest, inserted_at,
  updated_at, version_type, document_status, changes, version_sequence
) VALUES (
  '00000000-0000-0000-0000-00000000a004',
  '00000000-0000-0000-0000-00000000a001',
  '00000000-0000-0000-0000-00000000a003',
  'finance.invoice', 'pending', 'EUR', 125.00, '2025-01-15',
  '2025-01-15T12:00:00Z', repeat('a', 64),
  '{"source_id":"legacy-eur-invoice","currency":"EUR","total_amount":"125.00"}'::jsonb,
  true, '2025-01-15T12:00:00Z', '2025-01-15T12:00:00Z', 'initial',
  'active', '{}'::jsonb, 1
);

INSERT INTO finance_journal_entries (
  id, tenant_id, entry_date, entry_number, status, approval_status, currency,
  metadata, dimensions, inserted_at, updated_at, source_id, source_system,
  canonical_document_version_id, canonical_document_id
) VALUES (
  '00000000-0000-0000-0000-00000000a005',
  '00000000-0000-0000-0000-00000000a001',
  '2025-01-15', 'LEGACY-EUR-1', 'draft', 'draft', 'EUR',
  '{"fixture_case":"ambiguous_currency_history"}'::jsonb, '{}'::jsonb,
  '2025-01-15T12:00:00Z', '2025-01-15T12:00:00Z',
  'legacy-eur-invoice', 'synthetic_legacy',
  '00000000-0000-0000-0000-00000000a004',
  '00000000-0000-0000-0000-00000000a003'
);
