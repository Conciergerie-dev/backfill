# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.CapabilityBroker do
  @moduledoc """
  Closed vocabulary for outbound capabilities used by the standard application.

  Environment-specific grants were part of the retired fork runtime. The
  standard Backfill deployment enables every known capability and continues to
  reject unknown capability names.
  """

  @capabilities [
    :connector_read,
    :connector_write,
    :oauth_refresh,
    :webhook,
    :mail,
    :extension_http
  ]

  defmodule DeniedError do
    @moduledoc false
    defexception [:capability, :reason]

    @type t :: %__MODULE__{
            capability: atom(),
            reason: String.t()
          }

    @impl true
    def message(error) do
      "capability #{inspect(error.capability)} denied: #{error.reason}"
    end
  end

  @type capability ::
          :connector_read
          | :connector_write
          | :oauth_refresh
          | :webhook
          | :mail
          | :extension_http

  @spec capabilities() :: [capability()]
  def capabilities, do: @capabilities

  @spec authorize(capability()) :: :ok | {:error, DeniedError.t()}
  def authorize(capability) when capability in @capabilities do
    capability
    |> decision()
    |> emit_denial()
  end

  def authorize(capability) do
    capability
    |> denied("unknown capability")
    |> emit_denial()
  end

  @spec authorize!(capability()) :: :ok
  def authorize!(capability) do
    case authorize(capability) do
      :ok -> :ok
      {:error, error} -> raise error
    end
  end

  @spec allowed?(capability()) :: boolean()
  def allowed?(capability), do: authorize(capability) == :ok

  @doc "Returns the capabilities enabled in the standard application."
  @spec granted_capabilities!() :: [capability()]
  def granted_capabilities!, do: @capabilities

  defp decision(_capability), do: :ok

  defp denied(capability, reason) do
    {:error,
     %DeniedError{
       capability: capability,
       reason: reason
     }}
  end

  defp emit_denial({:error, %DeniedError{} = error} = denied) do
    :telemetry.execute(
      [:backfill, :capability, :denied],
      %{count: 1},
      %{
        capability: error.capability,
        reason: error.reason
      }
    )

    denied
  end

  defp emit_denial(:ok), do: :ok
end
