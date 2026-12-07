# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.Badge do
  @moduledoc """
  Badge component for status indicators and labels.
  """
  use Phoenix.Component

  @doc """
  Renders a badge with various styles and sizes.

  ## Examples

      <.badge>Default</.badge>
      <.badge variant="success">Active</.badge>
      <.badge variant="warning" size="sm">Pending</.badge>
      <.badge variant="error">Failed</.badge>
  """
  attr(:variant, :string,
    values: ~w(default success warning error info),
    default: "default",
    doc: "the badge color variant"
  )

  attr(:size, :string, values: ~w(sm md lg), default: "md", doc: "the badge size")
  attr(:class, :string, default: nil, doc: "additional CSS classes")
  attr(:rest, :global, doc: "arbitrary HTML attributes")

  slot(:inner_block, required: true, doc: "the badge content")

  def badge(assigns) do
    ~H"""
    <span
      class={[
        "inline-flex items-center font-medium rounded-full",
        size_class(@size),
        variant_class(@variant),
        @class
      ]}
      {@rest}
    >
      {render_slot(@inner_block)}
    </span>
    """
  end

  defp size_class("sm"), do: "px-2 py-0.5 text-xs"
  defp size_class("md"), do: "px-2.5 py-1 text-sm"
  defp size_class("lg"), do: "px-3 py-1.5 text-base"

  defp variant_class("default"),
    do: "bg-slate-100 text-slate-700 border border-slate-200"

  defp variant_class("success"),
    do: "bg-emerald-100 text-emerald-700 border border-emerald-200"

  defp variant_class("warning"),
    do: "bg-amber-100 text-amber-700 border border-amber-200"

  defp variant_class("error"), do: "bg-red-100 text-red-700 border border-red-200"
  defp variant_class("info"), do: "bg-blue-100 text-blue-700 border border-blue-200"
end
