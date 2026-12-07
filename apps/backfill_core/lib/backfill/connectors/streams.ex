# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Streams do
  @moduledoc "Declared import streams from registered native connector packages."
  alias Backfill.Connectors.Registry

  def available_streams(key) when is_atom(key), do: available_streams(Atom.to_string(key))

  def available_streams(key) when is_binary(key) do
    with {:ok, registrations} <- Registry.configured(),
         {:ok, registration} <- Registry.fetch(registrations, key) do
      registration.descriptor.streams
    else
      _unavailable -> []
    end
  end
end
