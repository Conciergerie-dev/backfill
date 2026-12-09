# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.CompanySwitch do
  @moduledoc "Whether a user may make a company their current one."

  alias Backfill.Accounts
  alias BackfillWeb.TenantResolver

  @spec allowed?(map() | nil, String.t()) :: boolean()
  def allowed?(nil, _tenant_id), do: false

  def allowed?(user, tenant_id) when is_binary(tenant_id) do
    primary_id = TenantResolver.primary_tenant_id()

    with {:ok, tenant_id} <- Ecto.UUID.cast(tenant_id),
         true <- is_nil(primary_id) or primary_id == tenant_id,
         {:ok, %{invite_status: :accepted}} <-
           Accounts.get_tenant_user_for_user_and_tenant(user.id, tenant_id) do
      true
    else
      _denied -> false
    end
  end

  def allowed?(_user, _tenant_id), do: false
end
