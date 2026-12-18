# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.NotificationPreferences do
  @moduledoc """
  Notification category defaults, persistence, unsubscribe tokens, and delivery gates.
  """

  alias Backfill.Accounts
  alias Backfill.Domains.Notifications, as: NotificationsDomain
  alias Backfill.TokenSalts

  @categories [
    %{
      category: :operational,
      label: "Operational alerts",
      description: "Connection health, import failures, and data issues.",
      disableable?: true
    },
    %{
      category: :digest_daily,
      label: "Daily digest",
      description: "A needs-attention summary when there is work to review.",
      disableable?: true
    },
    %{
      category: :digest_weekly,
      label: "Weekly digest",
      description: "A week-in-review summary for your company.",
      disableable?: true
    }
  ]

  @signed_token_max_age 30 * 24 * 60 * 60

  @type category ::
          :operational | :digest_daily | :digest_weekly

  @spec categories :: [category()]
  def categories, do: Enum.map(@categories, & &1.category)

  @spec visible_preferences(atom() | String.t() | nil) :: [map()]
  def visible_preferences(role) do
    role = normalize_role(role)

    @categories
    |> Enum.map(fn category ->
      Map.put(category, :email_enabled, default_enabled?(category.category, role))
    end)
  end

  @spec list_effective(String.t(), String.t(), atom() | String.t() | nil, keyword()) ::
          {:ok, [map()]} | {:error, term()}
  def list_effective(tenant_id, user_id, role, opts \\ []) do
    with {:ok, preferences} <-
           NotificationsDomain.list_notification_preferences(
             user_id,
             action_opts(tenant_id, opts)
           ) do
      stored = Map.new(preferences, &{&1.category, &1.email_enabled})

      effective =
        visible_preferences(role)
        |> Enum.map(fn preference ->
          enabled = Map.get(stored, preference.category, preference.email_enabled)
          Map.put(preference, :email_enabled, enabled)
        end)

      {:ok, effective}
    end
  end

  @spec email_enabled?(String.t(), String.t(), category() | String.t(), keyword()) :: boolean()
  def email_enabled?(tenant_id, user_id, category, opts \\ []) do
    category = normalize_category(category)

    if category do
      role = tenant_role(tenant_id, user_id)

      case get_preference(tenant_id, user_id, category, opts) do
        {:ok, nil} -> default_enabled?(category, role)
        {:ok, preference} -> preference.email_enabled
        {:error, _reason} -> default_enabled?(category, role)
      end
    else
      false
    end
  end

  @spec set_email_enabled(String.t(), String.t(), category() | String.t(), boolean(), keyword()) ::
          {:ok, struct()} | {:error, term()}
  def set_email_enabled(tenant_id, user_id, category, email_enabled, opts \\ []) do
    category = normalize_category!(category)

    upsert_preference(tenant_id, user_id, category, email_enabled, opts)
  end

  @spec set_email_enabled!(String.t(), String.t(), category() | String.t(), boolean(), keyword()) ::
          struct()
  def set_email_enabled!(tenant_id, user_id, category, email_enabled, opts \\ []) do
    case set_email_enabled(tenant_id, user_id, category, email_enabled, opts) do
      {:ok, preference} -> preference
      {:error, reason} -> raise "failed to update notification preference: #{inspect(reason)}"
    end
  end

  @spec unsubscribe_token(String.t(), String.t(), category() | String.t()) :: String.t()
  def unsubscribe_token(tenant_id, user_id, category) do
    Phoenix.Token.sign(
      token_context(),
      token_salt(),
      %{
        tenant_id: tenant_id,
        user_id: user_id,
        category: normalize_category!(category)
      }
    )
  end

  @spec unsubscribe_url(String.t(), String.t(), category() | String.t()) :: String.t()
  def unsubscribe_url(tenant_id, user_id, category) do
    token = unsubscribe_token(tenant_id, user_id, category)
    "#{base_url()}/email/unsubscribe?token=#{URI.encode_www_form(token)}"
  end

  @spec verify_unsubscribe_token(String.t()) ::
          {:ok, %{tenant_id: String.t(), user_id: String.t(), category: category()}}
          | {:error, term()}
  def verify_unsubscribe_token(token) do
    case Phoenix.Token.verify(token_context(), token_salt(), token,
           max_age: @signed_token_max_age
         ) do
      {:ok, %{tenant_id: tenant_id, user_id: user_id, category: category}} ->
        case normalize_category(category) do
          nil -> {:error, :invalid_category}
          category -> {:ok, %{tenant_id: tenant_id, user_id: user_id, category: category}}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @spec unsubscribe_with_token(String.t()) :: {:ok, struct()} | {:error, term()}
  def unsubscribe_with_token(token) do
    with {:ok, %{tenant_id: tenant_id, user_id: user_id, category: category}} <-
           verify_unsubscribe_token(token) do
      set_email_enabled(tenant_id, user_id, category, false, authorize?: false)
    end
  end

  def stream_for(:operational), do: transactional_stream()
  def stream_for(:digest_daily), do: broadcast_stream()
  def stream_for(:digest_weekly), do: broadcast_stream()
  def stream_for(_category), do: transactional_stream()

  def one_click_unsubscribe_category?(category) do
    normalize_category(category) in [:digest_daily, :digest_weekly]
  end

  def footer_unsubscribe_category?(category) do
    not is_nil(normalize_category(category))
  end

  defp get_preference(tenant_id, user_id, category, opts) do
    case NotificationsDomain.get_notification_preference(
           user_id,
           category,
           action_opts(tenant_id, Keyword.put_new(opts, :authorize?, false))
         ) do
      {:error, reason} when is_struct(reason, Ash.Error.Invalid) ->
        if not_found_error?(reason), do: {:ok, nil}, else: {:error, reason}

      result ->
        result
    end
  end

  defp upsert_preference(tenant_id, user_id, category, email_enabled, opts) do
    NotificationsDomain.create_notification_preference(
      %{
        tenant_id: tenant_id,
        user_id: user_id,
        category: category,
        email_enabled: email_enabled
      },
      action_opts(tenant_id, opts)
      |> Keyword.merge(
        upsert?: true,
        upsert_identity: :unique_user_category,
        upsert_fields: [:email_enabled]
      )
    )
  end

  defp action_opts(tenant_id, opts) do
    opts
    |> Keyword.take([:actor, :authorize?])
    |> Keyword.put(:tenant, tenant_id)
  end

  defp default_enabled?(:digest_daily, :viewer), do: false
  defp default_enabled?(_category, _role), do: true

  defp tenant_role(tenant_id, user_id) do
    case Accounts.get_tenant_user_for_user_and_tenant(user_id, tenant_id) do
      {:ok, %{role: role}} -> normalize_role(role)
      _ -> nil
    end
  end

  defp normalize_role(role) when is_atom(role), do: role

  defp normalize_role(role) when is_binary(role) do
    case role do
      "admin" -> :admin
      "member" -> :member
      "accountant" -> :accountant
      "viewer" -> :viewer
      _ -> nil
    end
  end

  defp normalize_role(_role), do: nil

  defp normalize_category!(category) do
    case normalize_category(category) do
      nil -> raise ArgumentError, "unknown notification category: #{inspect(category)}"
      category -> category
    end
  end

  defp normalize_category(category) when is_atom(category) do
    if category in categories(), do: category
  end

  defp normalize_category(category) when is_binary(category) do
    category
    |> String.trim()
    |> String.to_existing_atom()
    |> normalize_category()
  rescue
    ArgumentError -> nil
  end

  defp normalize_category(_category), do: nil

  def base_url do
    endpoint = Application.get_env(:backfill_app, BackfillWeb.Endpoint, [])
    url_config = Keyword.get(endpoint, :url, [])

    scheme =
      System.get_env("BACKFILL_PUBLIC_SCHEME") || Keyword.get(url_config, :scheme) || "https"

    host = System.get_env("BACKFILL_PUBLIC_HOST") || Keyword.get(url_config, :host) || "localhost"
    port = System.get_env("BACKFILL_PUBLIC_PORT") || Keyword.get(url_config, :port)

    base_url(scheme, host, port)
  end

  defp base_url(scheme, host, port) do
    case port do
      nil -> "#{scheme}://#{host}"
      80 when scheme == "http" -> "#{scheme}://#{host}"
      443 when scheme == "https" -> "#{scheme}://#{host}"
      port -> "#{scheme}://#{host}:#{port}"
    end
  end

  defp transactional_stream do
    System.get_env("POSTMARK_TRANSACTIONAL_STREAM") || "outbound"
  end

  defp broadcast_stream do
    System.get_env("POSTMARK_BROADCAST_STREAM") || "broadcast"
  end

  defp token_salt, do: TokenSalts.salt!(:email_unsubscribe)

  defp endpoint, do: Module.safe_concat(BackfillWeb, Endpoint)

  defp token_context do
    System.get_env("SECRET_KEY_BASE") ||
      Application.get_env(:backfill_app, endpoint(), [])
      |> Keyword.get(:secret_key_base)
  end

  defp not_found_error?(%Ash.Error.Invalid{errors: errors}) do
    Enum.any?(errors, &match?(%Ash.Error.Query.NotFound{}, &1))
  end
end
