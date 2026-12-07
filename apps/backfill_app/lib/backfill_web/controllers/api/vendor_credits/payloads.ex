# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.VendorCredits.Payloads do
  @moduledoc false

  alias Backfill.Domains.Document

  def fetch_latest_payload(vendor_credit_id, tenant_id, actor) do
    case Document.get_latest_document_version(vendor_credit_id, actor: actor, tenant: tenant_id) do
      {:ok, nil} -> %{}
      {:ok, version} -> version.payload || %{}
      {:error, _reason} -> %{}
    end
  end
end
