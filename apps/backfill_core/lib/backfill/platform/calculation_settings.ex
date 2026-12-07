# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.CalculationSettings do
  @moduledoc """
  Normalizes tenant-level draft calculation provider settings.

  Settings are stored on `Tenant.calculation_settings`. Empty settings are valid:
  a tenant with no installed calculation providers should still calculate local
  subtotals without warnings, conflicts, or provider defaults.
  """

  alias Backfill.Resources.Tenant

  @provider_types ~w(address shipping tax)
  @default_conflict_behavior "block_save"

  @defaults %{
    "providers" => %{},
    "provider_connections" => %{},
    "unresolved_conflict_behavior" => @default_conflict_behavior
  }

  @doc "Returns normalized calculation settings for a tenant or settings map."
  def get(%Tenant{} = tenant), do: normalize(tenant.calculation_settings || %{})
  def get(%{} = settings), do: normalize(settings)
  def get(_settings), do: @defaults

  @doc "Returns the preferred provider id for a component/provider type."
  def provider(settings, type) when is_binary(type) do
    settings
    |> get()
    |> get_in(["providers", type])
  end

  @doc "Returns the explicitly selected connector connection id for a provider type."
  def connection_id(settings, type) when is_binary(type) do
    settings
    |> get()
    |> get_in(["provider_connections", type])
  end

  @doc "Returns whether unresolved conflicts should block save."
  def block_save_on_conflict?(settings) do
    get(settings)["unresolved_conflict_behavior"] == "block_save"
  end

  @doc "Returns an empty provider summary keyed by supported provider concern."
  def empty_available_providers do
    Map.new(@provider_types, &{&1, []})
  end

  defp normalize(settings) when is_map(settings) do
    providers =
      settings
      |> provider_settings()
      |> Enum.reduce(%{}, fn {type, provider}, acc ->
        type = to_string(type)

        if type in @provider_types and present_string?(provider) do
          Map.put(acc, type, provider)
        else
          acc
        end
      end)

    behavior =
      settings
      |> setting_value("unresolved_conflict_behavior")
      |> normalize_conflict_behavior()

    provider_connections =
      settings
      |> setting_value("provider_connections")
      |> case do
        %{} = connections -> stringify_keys(connections)
        _ -> %{}
      end
      |> Enum.reduce(%{}, fn {type, connection_id}, acc ->
        if type in @provider_types and present_string?(connection_id) and
             Map.has_key?(providers, type) do
          Map.put(acc, type, connection_id)
        else
          acc
        end
      end)

    %{
      "providers" => providers,
      "provider_connections" => provider_connections,
      "unresolved_conflict_behavior" => behavior
    }
  end

  defp provider_settings(settings) do
    nested =
      settings
      |> setting_value("providers")
      |> case do
        %{} = providers -> stringify_keys(providers)
        _ -> %{}
      end

    # Accept legacy flat keys like %{"tax" => "avalara"} as a migration path,
    # but prefer the nested %{"providers" => %{...}} shape for new writes.
    Enum.reduce(@provider_types, nested, fn type, acc ->
      case setting_value(settings, type) do
        provider when is_binary(provider) ->
          if present_string?(provider), do: Map.put_new(acc, type, provider), else: acc

        _ ->
          acc
      end
    end)
  end

  defp normalize_conflict_behavior("block_save"), do: "block_save"
  defp normalize_conflict_behavior(_behavior), do: @default_conflict_behavior

  defp setting_value(settings, key) do
    Map.get(settings, key) || Map.get(settings, atom_key(key))
  end

  defp atom_key("address"), do: :address
  defp atom_key("providers"), do: :providers
  defp atom_key("provider_connections"), do: :provider_connections
  defp atom_key("shipping"), do: :shipping
  defp atom_key("tax"), do: :tax
  defp atom_key("unresolved_conflict_behavior"), do: :unresolved_conflict_behavior
  defp atom_key(_key), do: nil

  defp present_string?(value), do: is_binary(value) and String.trim(value) != ""

  defp stringify_keys(map) when is_map(map) do
    Map.new(map, fn {key, value} -> {to_string(key), value} end)
  end
end
