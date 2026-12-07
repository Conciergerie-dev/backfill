# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.PDF.Helpers do
  @moduledoc """
  Shared helpers for PDF generation with Typst.
  """

  alias Backfill.Money.Currency

  require Logger

  @doc """
  Render a Typst markup string (with EEx already evaluated) to a PDF binary.

  The compiler receives an empty, private filesystem root for each render. Pass
  required files through `:assets`; `:root_dir` cannot widen filesystem access.
  Application fonts, Typst's bundled fonts, and `:extra_fonts` remain available.
  """
  @spec render_to_pdf(String.t(), keyword()) :: {:ok, binary()} | {:error, term()}
  def render_to_pdf(typst_markup, opts \\ []) do
    root_dir =
      Path.join(
        System.tmp_dir!(),
        "backfill-pdf-#{Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)}"
      )

    with :ok <- File.mkdir(root_dir) do
      try do
        with :ok <- File.chmod(root_dir, 0o700) do
          compile_pdf(typst_markup, root_dir, opts)
        end
      after
        File.rm_rf(root_dir)
      end
    end
  end

  defp compile_pdf(typst_markup, root_dir, opts) do
    fonts_dir = :backfill_core |> :code.priv_dir() |> Path.join("fonts")
    embedded_fonts_dir = :typst |> :code.priv_dir() |> Path.join("fonts")
    fonts = [fonts_dir | Keyword.get(opts, :extra_fonts, [])] ++ [embedded_fonts_dir]

    assets =
      Enum.map(Keyword.get(opts, :assets, []), fn {key, value} -> {to_string(key), value} end)

    cache_fonts = Keyword.get(opts, :cache_fonts, true)

    # Typst.render_to_pdf/3 evaluates EEx. Our trusted templates were evaluated
    # already, so the resulting document must go directly to the compiler.
    pdf_opts = %Typst.NIF.PdfOptions{standards: []}

    case Typst.NIF.compile_pdf(typst_markup, root_dir, fonts, assets, cache_fonts, pdf_opts) do
      {:ok, pdf_binary} ->
        {:ok, pdf_binary}

      {:error, reason} ->
        Logger.error("Typst PDF render failed: #{inspect(reason)}")
        {:error, reason}
    end
  end

  @doc "Format a Decimal amount at its ISO exponent and include its currency code."
  @spec format_amount(Decimal.t() | nil, String.t()) :: String.t()
  def format_amount(nil, _currency), do: "—"

  def format_amount(amount, currency) do
    code = Currency.normalize_code!(currency)
    symbol = currency_symbol(code)

    formatted =
      amount
      |> Currency.round!(code)
      |> Decimal.to_string(:normal)

    "#{symbol}#{formatted} #{code}"
  end

  @spec currency_symbol(String.t()) :: String.t()
  def currency_symbol("USD"), do: "\\$"
  def currency_symbol("EUR"), do: "€"
  def currency_symbol("GBP"), do: "£"
  def currency_symbol("CAD"), do: "CA\\$"
  def currency_symbol("AUD"), do: "A\\$"
  def currency_symbol(_), do: ""

  @spec format_date(Date.t() | DateTime.t() | nil) :: String.t()
  def format_date(nil), do: "—"
  def format_date(%Date{} = d), do: Calendar.strftime(d, "%B %d, %Y")
  def format_date(%DateTime{} = dt), do: DateTime.to_date(dt) |> format_date()
  def format_date(_), do: "—"

  @spec format_datetime(DateTime.t() | nil) :: String.t()
  def format_datetime(%DateTime{} = dt), do: Calendar.strftime(dt, "%B %d, %Y at %I:%M %p UTC")
  def format_datetime(_), do: "—"

  @doc """
  Return a Typst content expression that displays the given text literally.

  Only interpolate the result in markup/content, never inside a Typst string or
  identifier. A quoted string passed to `text` avoids interpreting any markup,
  including labels, references, comments, math, or code in user-supplied values.
  """
  @spec escape(String.t() | nil) :: String.t()
  def escape(text) when is_binary(text) do
    literal =
      text
      |> String.replace("\\", "\\\\")
      |> String.replace("\"", "\\\"")
      |> String.replace(~r/[\x00-\x1F\x7F]/u, fn <<codepoint::utf8>> ->
        "\\u{#{Integer.to_string(codepoint, 16)}}"
      end)

    "#text(\"#{literal}\")"
  end

  def escape(_), do: ""
end
