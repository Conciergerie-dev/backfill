# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.IngressRegistry do
  @moduledoc """
  Compatibility facade for the GL mutation ingress inventory.

  `Backfill.Provenance.GlMutationRegistry` owns resource, action, production
  disposition, direct-writer, and ingress data. This module preserves the
  focused ingress API used by observation code and tests.
  """

  alias Backfill.Provenance.GlMutationRegistry

  @doc "Returns the complete, deterministic ingress disposition."
  @spec entries() :: [map()]
  defdelegate entries(), to: GlMutationRegistry, as: :ingress_families

  @doc "Returns one ingress family or raises for an unreviewed identifier."
  @spec fetch!(atom()) :: map()
  defdelegate fetch!(id), to: GlMutationRegistry, as: :fetch_ingress!

  @doc "Finds provenance-relevant source callsites not owned by a registry entry."
  @spec audit(Path.t()) :: :ok | {:error, [map()]}
  defdelegate audit(repo_root), to: GlMutationRegistry, as: :audit_ingress
end
