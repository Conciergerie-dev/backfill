# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Stripe.Signature.Behaviour do
  @moduledoc """
  Behaviour for Stripe webhook signature verification.
  """

  @callback verify(binary(), binary(), binary()) :: {:ok, integer()} | {:error, atom()}
end
