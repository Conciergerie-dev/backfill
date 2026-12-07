# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Stripe.Signature do
  @moduledoc """
  Host-owned Stripe webhook signature verification.

  Connector routes and platform billing both use this module for Stripe's
  `Stripe-Signature` header. It intentionally lives outside the legacy Elixir
  connector namespace.
  """

  @behaviour Backfill.Stripe.Signature.Behaviour

  @tolerance 300

  @doc """
  Verifies a Stripe webhook signature.
  """
  def verify(raw_body, signature_header, secret)
      when is_binary(raw_body) and is_binary(signature_header) and is_binary(secret) do
    with {:ok, timestamp, signature} <- parse_header(signature_header),
         :ok <- check_timestamp(timestamp),
         :ok <- verify_signature(raw_body, timestamp, signature, secret) do
      {:ok, timestamp}
    end
  end

  def verify(_raw_body, _signature_header, _secret), do: {:error, :invalid_arguments}

  @doc """
  Same as `verify/3` but raises on error.
  """
  def verify!(raw_body, signature_header, secret) do
    case verify(raw_body, signature_header, secret) do
      {:ok, timestamp} -> {:ok, timestamp}
      {:error, reason} -> raise "Stripe signature verification failed: #{reason}"
    end
  end

  defp parse_header(header) do
    parts =
      header
      |> String.split(",")
      |> Enum.map(&String.split(&1, "=", parts: 2))
      |> Enum.into(%{}, fn
        [key, value] -> {key, value}
        _ -> {nil, nil}
      end)

    with timestamp when not is_nil(timestamp) <- Map.get(parts, "t"),
         signature when not is_nil(signature) <- Map.get(parts, "v1"),
         {timestamp_int, ""} <- Integer.parse(timestamp) do
      {:ok, timestamp_int, signature}
    else
      _ -> {:error, :invalid_signature_format}
    end
  end

  defp check_timestamp(timestamp) do
    now = System.system_time(:second)

    if abs(now - timestamp) > @tolerance do
      {:error, :timestamp_too_old}
    else
      :ok
    end
  end

  defp verify_signature(payload, timestamp, expected_signature, secret) do
    computed_signature =
      :crypto.mac(:hmac, :sha256, secret, "#{timestamp}.#{payload}")
      |> Base.encode16(case: :lower)

    if Plug.Crypto.secure_compare(computed_signature, expected_signature) do
      :ok
    else
      {:error, :signature_mismatch}
    end
  end
end
