# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.AddressDisplay do
  @moduledoc """
  Read-only mailing-label renderer for an address snapshot or Address struct.

  Accepts either a map (e.g. the `billing_address` jsonb snapshot on a
  document) or a `%Backfill.Resources.Finance.Address{}` record. Keys may be
  strings or atoms. Renders a canonical US-style mailing block:

      {addressee}
      Attn: {attention}
      {line1}
      {line2}
      {line3}
      {city}, {state} {postal_code}
      {country}
      {phone}

  Lines with no content are omitted. When the address is empty, renders
  nothing (falls back to the `fallback` slot if provided).
  """
  use Phoenix.Component

  attr(:document, :map, required: true)

  def document_addresses(assigns) do
    ~H"""
    <div :for={{label, address} <- [{"Billing Address", @document.billing_address}, {"Shipping Address", @document.shipping_address}]}
      :if={address && map_size(address) > 0} class="mt-4">
      <div class="text-xs font-semibold uppercase tracking-wide text-base-content/60 mb-1">{label}</div>
      <.address_display address={address} />
    </div>
    """
  end

  attr(:address, :any,
    default: nil,
    doc: "Address map, Address struct, or nil"
  )

  attr(:class, :string, default: "")

  slot(:fallback, doc: "Rendered when address is empty or nil")

  def address_display(assigns) do
    assigns = assign(assigns, :lines, build_lines(assigns.address))

    ~H"""
    <div class={["text-sm leading-snug text-base-content/80", @class]}>
      <%= if @lines == [] do %>
        {render_slot(@fallback)}
      <% else %>
        <%= for line <- @lines do %>
          <div>{line}</div>
        <% end %>
      <% end %>
    </div>
    """
  end

  defp build_lines(nil), do: []

  defp build_lines(address) when is_map(address) do
    [
      get(address, :addressee),
      prefix("Attn: ", get(address, :attention)),
      get(address, :line1),
      get(address, :line2),
      get(address, :line3),
      city_state_zip(address),
      get(address, :country),
      get(address, :phone)
    ]
    |> Enum.reject(&blank?/1)
  end

  defp city_state_zip(address) do
    city = get(address, :city)
    state = get(address, :state)
    postal = get(address, :postal_code)

    locality =
      [state, postal]
      |> Enum.reject(&blank?/1)
      |> Enum.join(" ")

    case {blank?(city), locality} do
      {true, ""} -> nil
      {true, locality} -> locality
      {false, ""} -> city
      {false, locality} -> "#{city}, #{locality}"
    end
  end

  defp get(map, key) when is_atom(key) do
    Map.get(map, key) || Map.get(map, Atom.to_string(key))
  end

  defp prefix(_prefix, nil), do: nil
  defp prefix(_prefix, ""), do: nil
  defp prefix(prefix, value), do: prefix <> value

  defp blank?(nil), do: true
  defp blank?(""), do: true
  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(_), do: false
end
