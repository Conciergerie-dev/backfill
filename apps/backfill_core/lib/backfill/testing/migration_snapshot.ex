# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.MigrationSnapshot do
  @moduledoc "Captures stable facts for the immutable legacy upgrade fixture."

  @tenant_id "00000000-0000-0000-0000-00000000a001"

  @spec sql() :: String.t()
  def sql do
    """
    SELECT json_build_object(
      'tenant_count', (SELECT count(*) FROM tenants WHERE id = '#{@tenant_id}'::uuid),
      'account_count', (SELECT count(*) FROM finance_accounts WHERE tenant_id = '#{@tenant_id}'::uuid),
      'missing_account_code_count', (
        SELECT count(*) FROM finance_accounts
        WHERE tenant_id = '#{@tenant_id}'::uuid AND code IS NULL
      ),
      'canonical_version_count', (
        SELECT count(*) FROM canonical_versions WHERE tenant_id = '#{@tenant_id}'::uuid
      ),
      'pending_version_count', (
        SELECT count(*) FROM canonical_versions
        WHERE tenant_id = '#{@tenant_id}'::uuid AND status = 'pending'
      ),
      'journal_entry_count', (
        SELECT count(*) FROM finance_journal_entries WHERE tenant_id = '#{@tenant_id}'::uuid
      ),
      'ambiguous_currency_count', (
        SELECT count(*) FROM finance_journal_entries AS entry
        WHERE entry.tenant_id = '#{@tenant_id}'::uuid
          AND COALESCE(
            to_jsonb(entry)->>'primary_transaction_currency',
            to_jsonb(entry)->>'currency'
          ) = 'EUR'
          AND to_jsonb(entry)->>'functional_currency' IS NULL
          AND to_jsonb(entry)->>'rate_provenance' IS NULL
      ),
      'account_ownership_count', (
        SELECT count(*) FROM finance_accounts WHERE tenant_id = '#{@tenant_id}'::uuid
      )
    )::text
    """
  end

  @spec validate(map(), map()) :: map()
  def validate(pre, post) do
    preserved_keys =
      ~w(tenant_count account_count canonical_version_count journal_entry_count account_ownership_count)

    changed =
      Enum.filter(preserved_keys, fn key -> Map.get(pre, key) != Map.get(post, key) end)

    ambiguous_coerced? =
      Map.get(pre, "ambiguous_currency_count", 0) > 0 and
        Map.get(post, "ambiguous_currency_count", 0) == 0

    %{
      "passed" => changed == [] and not ambiguous_coerced?,
      "changed_preservation_keys" => changed,
      "ambiguous_history_silently_coerced" => ambiguous_coerced?,
      "pre" => pre,
      "post" => post
    }
  end
end
