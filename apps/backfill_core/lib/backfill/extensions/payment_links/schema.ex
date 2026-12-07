# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Extensions.PaymentLinks.Schema do
  @moduledoc """
  Typed schema for payment link data.

  Provides compile-time type safety and validation for data stored
  in the generic extension_data table.
  """

  defstruct [
    :token,
    :url,
    :status,
    :link_type,
    :expires_at,
    :paid_at,
    :stripe_payment_intent_id,
    :stripe_checkout_session_id,
    :amount_received,
    :currency,
    :created_at
  ]

  @type status :: :active | :paid | :expired | :cancelled

  @type t :: %__MODULE__{
          token: String.t() | nil,
          url: String.t(),
          status: String.t(),
          link_type: String.t(),
          expires_at: DateTime.t() | nil,
          paid_at: DateTime.t() | nil,
          stripe_payment_intent_id: String.t() | nil,
          stripe_checkout_session_id: String.t() | nil,
          amount_received: integer() | nil,
          currency: String.t() | nil,
          created_at: DateTime.t()
        }

  @valid_statuses ~w(active paid expired cancelled)

  @doc """
  Creates a new PaymentLinks schema from attributes.

  ## Parameters
    - attrs: Map with the following keys:
      - `:token` - Required. The signed Phoenix.Token
      - `:url` - Required. The payment link URL
      - `:status` - Optional. Defaults to "active"
      - `:expires_at` - Optional. DateTime when link expires
      - Other optional fields

  ## Returns
    - `{:ok, %Schema{}}` if valid
    - `{:error, reason}` if validation fails
  """
  def new(attrs) when is_map(attrs) do
    attrs = normalize_keys(attrs)
    link_type = Map.get(attrs, :link_type, "backfill")

    with {:ok, url} <- fetch_required(attrs, :url),
         {:ok, token} <- validate_token(attrs, link_type),
         {:ok, status} <- validate_status(Map.get(attrs, :status, "active")) do
      {:ok,
       %__MODULE__{
         token: token,
         url: url,
         status: status,
         link_type: link_type,
         expires_at: parse_datetime(Map.get(attrs, :expires_at)),
         paid_at: parse_datetime(Map.get(attrs, :paid_at)),
         stripe_payment_intent_id: Map.get(attrs, :stripe_payment_intent_id),
         stripe_checkout_session_id: Map.get(attrs, :stripe_checkout_session_id),
         amount_received: Map.get(attrs, :amount_received),
         currency: Map.get(attrs, :currency),
         created_at: parse_datetime(Map.get(attrs, :created_at)) || DateTime.utc_now()
       }}
    end
  end

  @doc """
  Creates a new PaymentLinks schema, raising on error.
  """
  def new!(attrs) do
    case new(attrs) do
      {:ok, schema} -> schema
      {:error, reason} -> raise ArgumentError, "Invalid PaymentLinks.Schema: #{inspect(reason)}"
    end
  end

  @doc """
  Converts the schema to a map suitable for storage.
  """
  def to_map(%__MODULE__{} = schema) do
    %{
      "token" => schema.token,
      "url" => schema.url,
      "status" => schema.status,
      "link_type" => schema.link_type,
      "expires_at" => datetime_to_iso(schema.expires_at),
      "paid_at" => datetime_to_iso(schema.paid_at),
      "stripe_payment_intent_id" => schema.stripe_payment_intent_id,
      "stripe_checkout_session_id" => schema.stripe_checkout_session_id,
      "amount_received" => schema.amount_received,
      "currency" => schema.currency,
      "created_at" => datetime_to_iso(schema.created_at)
    }
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end

  @doc """
  Marks the payment link as paid.
  """
  def mark_paid(%__MODULE__{} = schema, attrs \\ %{}) do
    attrs = normalize_keys(attrs)

    %{
      schema
      | status: "paid",
        paid_at: parse_datetime(Map.get(attrs, :paid_at)) || DateTime.utc_now(),
        stripe_payment_intent_id: Map.get(attrs, :stripe_payment_intent_id),
        stripe_checkout_session_id: Map.get(attrs, :stripe_checkout_session_id),
        amount_received: Map.get(attrs, :amount_received),
        currency: Map.get(attrs, :currency)
    }
  end

  @doc """
  Marks the payment link as expired.
  """
  def mark_expired(%__MODULE__{} = schema) do
    %{schema | status: "expired"}
  end

  @doc """
  Marks the payment link as cancelled.
  """
  def mark_cancelled(%__MODULE__{} = schema) do
    %{schema | status: "cancelled"}
  end

  @doc """
  Checks if the payment link is active.
  """
  def active?(%__MODULE__{status: "active"}), do: true
  def active?(%__MODULE__{}), do: false

  @doc """
  Checks if the payment link has been paid.
  """
  def paid?(%__MODULE__{status: "paid"}), do: true
  def paid?(%__MODULE__{}), do: false

  @doc """
  Checks if the payment link is a Stripe-hosted link.
  """
  def stripe_hosted?(%__MODULE__{link_type: "stripe_hosted"}), do: true
  def stripe_hosted?(%__MODULE__{}), do: false

  @doc """
  Returns all valid statuses.
  """
  def valid_statuses, do: @valid_statuses

  # Private helpers

  defp fetch_required(attrs, key) do
    case Map.get(attrs, key) do
      nil -> {:error, {:missing_required_field, key}}
      value -> {:ok, value}
    end
  end

  defp validate_token(_attrs, "stripe_hosted"), do: {:ok, nil}
  defp validate_token(attrs, _link_type), do: fetch_required(attrs, :token)

  defp validate_status(status) when status in @valid_statuses do
    {:ok, status}
  end

  defp validate_status(status) do
    {:error, {:invalid_status, status, @valid_statuses}}
  end

  defp parse_datetime(nil), do: nil
  defp parse_datetime(%DateTime{} = dt), do: dt

  defp parse_datetime(string) when is_binary(string) do
    case DateTime.from_iso8601(string) do
      {:ok, dt, _offset} -> dt
      {:error, _} -> nil
    end
  end

  defp parse_datetime(_), do: nil

  defp datetime_to_iso(nil), do: nil
  defp datetime_to_iso(%DateTime{} = dt), do: DateTime.to_iso8601(dt)

  defp normalize_keys(map) when is_map(map) do
    Map.new(map, fn
      {k, v} when is_binary(k) ->
        key =
          try do
            String.to_existing_atom(k)
          rescue
            ArgumentError -> k
          end

        {key, v}

      {k, v} ->
        {k, v}
    end)
  end
end
