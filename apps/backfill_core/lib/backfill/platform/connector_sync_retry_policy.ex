# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.ConnectorSyncRetryPolicy do
  @moduledoc """
  Default retry and backoff contract for connector stream syncs.
  """

  alias Backfill.Resources.ImportJob

  @default_max_attempts 3
  @default_backoff_seconds [60, 300]
  @default_jitter_seconds 0
  @retryable_markers [
    "429",
    "500",
    "502",
    "503",
    "504",
    "closed",
    "connection_refused",
    "econnrefused",
    "econnreset",
    "rate limit",
    "rate_limited",
    "temporarily",
    "timeout",
    "timed out"
  ]
  @terminal_markers [
    "api_key_not_found",
    "credentials",
    "qbo_credentials_not_found",
    "qbo_realm_id_missing",
    "unsupported connector",
    "unsupported_connector",
    "unsupported stream",
    "unsupported_stream"
  ]
  @retryable_error_classes [
    "network",
    "provider_unavailable",
    "rate_limited",
    "server_error"
  ]
  @terminal_error_classes [
    "auth",
    "reauth_required",
    "validation"
  ]

  def default_max_attempts, do: @default_max_attempts

  def default_policy do
    %{
      "maxAttempts" => @default_max_attempts,
      "backoffSeconds" => @default_backoff_seconds,
      "jitterSeconds" => @default_jitter_seconds
    }
  end

  def backoff(%Oban.Job{attempt: attempt}), do: backoff_seconds(attempt)

  def backoff_seconds(attempt) when is_integer(attempt) and attempt > 0 do
    Enum.at(@default_backoff_seconds, attempt - 1, List.last(@default_backoff_seconds))
  end

  def backoff_seconds(_attempt), do: List.first(@default_backoff_seconds)

  def retryable?(%{error_class: error_class}) when error_class in @terminal_error_classes,
    do: false

  def retryable?(%{"errorClass" => error_class}) when error_class in @terminal_error_classes,
    do: false

  def retryable?(%{retryable: retryable}) when is_boolean(retryable), do: retryable
  def retryable?(%{"retryable" => retryable}) when is_boolean(retryable), do: retryable

  def retryable?(%{error_class: error_class}) when error_class in @retryable_error_classes,
    do: true

  def retryable?(%{"errorClass" => error_class}) when error_class in @retryable_error_classes,
    do: true

  def retryable?(reason) do
    normalized = normalize_reason(reason)

    cond do
      Enum.any?(@terminal_markers, &String.contains?(normalized, &1)) -> false
      Enum.any?(@retryable_markers, &String.contains?(normalized, &1)) -> true
      true -> true
    end
  end

  def error_details(reason, %ImportJob{} = job, now \\ DateTime.utc_now()) do
    reason_details = structured_reason_details(reason)

    %{
      "message" => format_reason(reason),
      "reason" => inspect(reason),
      "connector" => job.connector,
      "stream" => job.stream,
      "job_type" => to_string(job.job_type),
      "retry" => retry_metadata(reason, job, now)
    }
    |> Map.merge(reason_details)
  end

  def retry_metadata(reason, %ImportJob{} = job, now \\ DateTime.utc_now()) do
    attempt = job.error_count + 1
    max_attempts = job.max_retries || @default_max_attempts
    retryable? = retryable?(reason)
    exhausted? = attempt >= max_attempts

    next_retry_in_seconds =
      if retryable? && !exhausted? do
        retry_after_seconds(reason) || backoff_seconds(attempt)
      end

    %{
      "attempt" => attempt,
      "maxAttempts" => max_attempts,
      "retryable" => retryable?,
      "exhausted" => exhausted?,
      "backoffSeconds" => @default_backoff_seconds,
      "jitterSeconds" => @default_jitter_seconds,
      "nextRetryInSeconds" => next_retry_in_seconds,
      "nextRetryAt" => next_retry_at(now, next_retry_in_seconds)
    }
  end

  def terminal?(reason, %ImportJob{} = job) do
    attempt = job.error_count
    max_attempts = job.max_retries || @default_max_attempts

    !retryable?(reason) || attempt >= max_attempts
  end

  def format_reason(reason) when is_binary(reason), do: reason
  def format_reason(%{message: message}) when is_binary(message), do: message
  def format_reason(%{"message" => message}) when is_binary(message), do: message
  def format_reason(reason), do: inspect(reason)

  def retry_after_seconds(reason) do
    case retry_after_ms(reason) do
      ms when is_integer(ms) and ms > 0 -> ceil(ms / 1_000)
      _value -> nil
    end
  end

  defp normalize_reason(reason) do
    reason
    |> format_reason()
    |> String.downcase()
  end

  defp next_retry_at(_now, nil), do: nil

  defp next_retry_at(now, seconds) do
    now
    |> DateTime.add(seconds, :second)
    |> DateTime.to_iso8601()
  end

  defp structured_reason_details(%{error_class: error_class} = reason) do
    %{
      "errorClass" => error_class,
      "providerStatus" => Map.get(reason, :provider_status),
      "retryable" => Map.get(reason, :retryable),
      "retryAfterMs" => Map.get(reason, :retry_after_ms)
    }
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.new()
  end

  defp structured_reason_details(%{"errorClass" => error_class} = reason) do
    %{
      "errorClass" => error_class,
      "providerStatus" => Map.get(reason, "providerStatus"),
      "retryable" => Map.get(reason, "retryable"),
      "retryAfterMs" => Map.get(reason, "retryAfterMs")
    }
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.new()
  end

  defp structured_reason_details(_reason), do: %{}

  defp retry_after_ms(%{retry_after_ms: value}), do: positive_integer(value)
  defp retry_after_ms(%{"retryAfterMs" => value}), do: positive_integer(value)
  defp retry_after_ms(%{"retry_after_ms" => value}), do: positive_integer(value)
  defp retry_after_ms(_reason), do: nil

  defp positive_integer(value) when is_integer(value) and value > 0, do: value

  defp positive_integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {parsed, ""} when parsed > 0 -> parsed
      _parse_error -> nil
    end
  end

  defp positive_integer(_value), do: nil
end
