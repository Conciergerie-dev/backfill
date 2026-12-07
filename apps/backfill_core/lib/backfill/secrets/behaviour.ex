# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Secrets.Behaviour do
  @moduledoc """
  Behaviour for the Backfill.Secrets context module.
  """

  @callback create_secret(map()) :: {:ok, term()} | {:error, term()}
  @callback get_by_ref(term(), String.t() | nil, String.t()) :: term() | nil
  @callback get_by_name(term(), String.t(), String.t()) :: term() | nil
  @callback list_by_ref(term(), String.t()) :: [term()]
  @callback update_secret(term(), map()) :: {:ok, term()} | {:error, term()}
  @callback revoke_secret(term()) :: {:ok, term()} | {:error, term()}
  @callback delete_secret(term()) :: {:ok, term()} | {:error, term()}
  @callback rotate_secret(term(), String.t()) :: {:ok, term()} | {:error, term()}
end
