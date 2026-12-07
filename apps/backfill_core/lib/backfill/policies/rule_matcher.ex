# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.RuleMatcher do
  @moduledoc """
  Evaluates posting rules against document payloads.

  Supports multiple rule types:
  - `category_match` - Matches expenses by category name
  - `vendor_match` - Matches by vendor name using regex patterns
  - `amount_threshold` - Matches by minimum/maximum amount thresholds

  ## Policy Config Structure

  The policy_config map should contain:
  - `rule_type` - One of "category_match", "vendor_match", "amount_threshold"
  - `conditions` - A map with the matching criteria
  - `target_account_id` - UUID of the target account
  - `target_account_code` - Denormalized account code (optional)

  ## Examples

      # Category match
      %{
        "rule_type" => "category_match",
        "conditions" => %{"category" => "Software"},
        "target_account_id" => "uuid",
        "target_account_code" => "5200"
      }

      # Vendor match with regex
      %{
        "rule_type" => "vendor_match",
        "conditions" => %{"vendor_pattern" => "AWS|Amazon"},
        "target_account_id" => "uuid"
      }

      # Amount threshold
      %{
        "rule_type" => "amount_threshold",
        "conditions" => %{"min_amount" => 1000},
        "target_account_id" => "uuid"
      }
  """

  @doc """
  Checks if a policy config matches the given payload.

  Returns `true` if the rule conditions match the payload, `false` otherwise.
  """
  @spec match?(map(), map()) :: boolean()
  def match?(policy_config, payload) when is_map(policy_config) and is_map(payload) do
    case policy_config["rule_type"] do
      "category_match" -> match_category(policy_config, payload)
      "vendor_match" -> match_vendor(policy_config, payload)
      "amount_threshold" -> match_amount(policy_config, payload)
      _ -> false
    end
  end

  def match?(_, _), do: false

  @doc """
  Returns the target account code from a policy config.
  """
  @spec get_target_account_code(map()) :: String.t() | nil
  def get_target_account_code(%{"target_account_code" => code}) when is_binary(code), do: code
  def get_target_account_code(_), do: nil

  @doc """
  Returns the target account ID from a policy config.
  """
  @spec get_target_account_id(map()) :: String.t() | nil
  def get_target_account_id(%{"target_account_id" => id}) when is_binary(id), do: id
  def get_target_account_id(_), do: nil

  # Private matchers

  defp match_category(%{"conditions" => %{"category" => category}}, payload)
       when is_binary(category) do
    payload_category = get_payload_field(payload, "category")
    normalize_string(payload_category) == normalize_string(category)
  end

  defp match_category(_, _), do: false

  defp match_vendor(%{"conditions" => %{"vendor_pattern" => pattern}}, payload)
       when is_binary(pattern) do
    vendor_name = get_payload_field(payload, "vendor_name")

    if is_binary(vendor_name) and String.trim(vendor_name) != "" do
      case Regex.compile(pattern, [:caseless]) do
        {:ok, regex} -> Regex.match?(regex, vendor_name)
        {:error, _} -> vendor_name == pattern
      end
    else
      false
    end
  end

  defp match_vendor(_, _), do: false

  defp match_amount(%{"conditions" => conditions}, payload) do
    amount = get_payload_amount(payload)

    if is_nil(amount) do
      false
    else
      min_ok = check_min_amount(conditions, amount)
      max_ok = check_max_amount(conditions, amount)
      min_ok and max_ok
    end
  end

  defp check_min_amount(%{"min_amount" => min}, amount) when is_number(min) do
    Decimal.compare(amount, Decimal.new(min)) in [:gt, :eq]
  end

  defp check_min_amount(_, _), do: true

  defp check_max_amount(%{"max_amount" => max}, amount) when is_number(max) do
    Decimal.compare(amount, Decimal.new(max)) in [:lt, :eq]
  end

  defp check_max_amount(_, _), do: true

  defp get_payload_field(payload, field) do
    # Try both top-level and nested payload access
    case payload do
      %{"payload" => inner} when is_map(inner) ->
        Map.get(inner, field) || Map.get(payload, field)

      _ ->
        Map.get(payload, field)
    end
  end

  defp get_payload_amount(payload) do
    amount =
      get_payload_field(payload, "total_amount") ||
        get_payload_field(payload, "amount")

    case amount do
      %Decimal{} = d -> d
      n when is_integer(n) -> Decimal.new(n)
      n when is_float(n) -> Decimal.from_float(n)
      s when is_binary(s) -> parse_decimal(s)
      _ -> nil
    end
  end

  defp parse_decimal(str) do
    case Decimal.parse(str) do
      {d, _} -> d
      :error -> nil
    end
  end

  defp normalize_string(nil), do: nil
  defp normalize_string(str) when is_binary(str), do: String.downcase(String.trim(str))
  defp normalize_string(other), do: other
end
