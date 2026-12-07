# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.ResourceReactor do
  @moduledoc """
  Required reactor seam for a registered shared resource writer.

  The legacy callback is part of the deploy-safety contract because a
  pre-enforcement after-save disposition can invoke it before the resource is
  eligible for covered persistence.
  """

  @callback __resource_writer_step__() :: map()
  @callback persist_legacy(args :: map(), context :: map()) ::
              {:ok, map()} | {:error, term()}
end
