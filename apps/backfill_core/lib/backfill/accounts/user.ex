# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Accounts.User do
  @moduledoc """
  Ecto schema for users with authentication support.

  Users can belong to multiple tenants via the `tenant_users` junction table.
  Each membership supplies the user’s role in that tenant.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "users" do
    field(:email, :string)
    field(:hashed_password, :string, redact: true)
    field(:password, :string, virtual: true, redact: true)
    field(:first_name, :string)
    field(:last_name, :string)
    field(:phone, :string)
    # Keep :name column for backwards compat during migration period
    field(:name, :string)
    field(:confirmed_at, :utc_datetime)
    field(:authenticated_at, :utc_datetime, virtual: true)

    # System admin flag - grants access to Oban, LiveDashboard, etc.
    field(:is_system_admin, :boolean, default: false)

    # MFA (TOTP) enabled flag
    field(:totp_enabled, :boolean, default: false)
    field(:totp_secret, Backfill.Encrypted.Binary, redact: true)
    field(:totp_last_counter, :integer)

    # Soft-deactivation timestamp (set by system admin)
    field(:deactivated_at, :utc_datetime_usec)

    # Preferred tenant to land in after login (nullable — falls back to the first accepted membership)
    field(:default_tenant_id, :binary_id)

    # Users can belong to multiple tenants via tenant_users
    has_many(:tenant_users, Backfill.Resources.TenantUser, foreign_key: :user_id)

    timestamps(type: :utc_datetime)
  end

  @doc """
  Returns the user's full name by combining first_name and last_name.
  Falls back to the legacy :name field if first/last are not set.
  """
  def full_name(%__MODULE__{first_name: first, last_name: last})
      when is_binary(first) and is_binary(last) do
    case {String.trim(first), String.trim(last)} do
      {"", ""} -> nil
      {f, ""} -> f
      {"", l} -> l
      {f, l} -> "#{f} #{l}"
    end
  end

  def full_name(%__MODULE__{name: name}) when is_binary(name), do: name
  def full_name(_), do: nil

  @doc """
  A user changeset for registering or changing the email.

  It requires the email to change otherwise an error is added.

  ## Options

    * `:validate_unique` - Set to false if you don't want to validate the
      uniqueness of the email, useful when displaying live validations.
      Defaults to `true`.
  """
  def email_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:email])
    |> validate_email(opts)
  end

  defp validate_email(changeset, opts) do
    changeset =
      changeset
      |> validate_required([:email])
      |> validate_format(:email, ~r/^[^@,;\s]+@[^@,;\s]+$/,
        message: "must have the @ sign and no spaces"
      )
      |> validate_length(:email, max: 160)

    if Keyword.get(opts, :validate_unique, true) do
      changeset
      |> unsafe_validate_unique(:email, Backfill.Repo)
      |> unique_constraint(:email)
      |> validate_email_changed()
    else
      changeset
    end
  end

  defp validate_email_changed(changeset) do
    if get_field(changeset, :email) && get_change(changeset, :email) == nil do
      add_error(changeset, :email, "did not change")
    else
      changeset
    end
  end

  @doc """
  A changeset for registration.
  Used when creating a new user during signup.
  Tenant association is handled separately via TenantUser.
  """
  def registration_changeset(user, attrs) do
    user
    |> cast(attrs, [:email, :first_name, :last_name])
    |> validate_required([:email])
    |> validate_format(:email, ~r/^[^@,;\s]+@[^@,;\s]+$/,
      message: "must have the @ sign and no spaces"
    )
    |> validate_length(:email, max: 160)
    |> unsafe_validate_unique(:email, Backfill.Repo)
    |> unique_constraint(:email)
    |> sync_name_field()
  end

  @doc """
  A changeset for updating user profile settings (first_name, last_name, phone).
  """
  def profile_changeset(user, attrs) do
    user
    |> cast(attrs, [:first_name, :last_name, :phone, :default_tenant_id])
    |> validate_required([:first_name, :last_name])
    |> validate_length(:first_name, max: 100)
    |> validate_length(:last_name, max: 100)
    |> validate_length(:phone, max: 30)
    |> sync_name_field()
  end

  # Sync the legacy name field from first_name + last_name for backwards compat
  defp sync_name_field(changeset) do
    first = get_field(changeset, :first_name)
    last = get_field(changeset, :last_name)

    if first || last do
      name =
        [first, last]
        |> Enum.filter(& &1)
        |> Enum.join(" ")
        |> String.trim()

      put_change(changeset, :name, name)
    else
      changeset
    end
  end

  @doc """
  A changeset for updating TOTP (MFA) status.
  """
  def totp_changeset(user, enabled) when is_boolean(enabled) do
    user
    |> change(totp_enabled: enabled)
  end

  def password_changeset(user, attrs) do
    user
    |> cast(attrs, [:password])
    |> validate_required([:password])
    |> validate_length(:password, min: 12)
    |> validate_length(:password, max: 72, count: :bytes)
    |> validate_confirmation(:password, required: true)
    |> then(fn changeset ->
      if changeset.valid? do
        changeset
        |> put_change(:hashed_password, Bcrypt.hash_pwd_salt(get_change(changeset, :password)))
        |> delete_change(:password)
      else
        changeset
      end
    end)
  end

  def valid_password?(%__MODULE__{hashed_password: hash}, password)
      when is_binary(hash) and is_binary(password) and byte_size(password) <= 72 do
    Bcrypt.verify_pass(password, hash)
  end

  def valid_password?(_, _) do
    Bcrypt.no_user_verify()
    false
  end

  @doc """
  Confirms the account by setting `confirmed_at`.
  """
  def confirm_changeset(user) do
    now = DateTime.utc_now(:second)
    change(user, confirmed_at: now)
  end
end
