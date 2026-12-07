# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.EndpointTest do
  use ExUnit.Case, async: false

  @signing_env "BACKFILL_SESSION_SIGNING_SALT"
  @encryption_env "BACKFILL_SESSION_ENCRYPTION_SALT"

  setup do
    original_signing_env = System.get_env(@signing_env)
    original_encryption_env = System.get_env(@encryption_env)
    original_signing_config = Application.get_env(:backfill_app, :signing_salt)
    original_encryption_config = Application.get_env(:backfill_app, :encryption_salt)

    on_exit(fn ->
      restore_env(@signing_env, original_signing_env)
      restore_env(@encryption_env, original_encryption_env)
      restore_config(:signing_salt, original_signing_config)
      restore_config(:encryption_salt, original_encryption_config)
    end)

    :ok
  end

  test "session options use runtime salt env vars" do
    System.put_env(@signing_env, "runtime-signing-salt")
    System.put_env(@encryption_env, "runtime-encryption-salt")

    options = BackfillWeb.Endpoint.session_options()

    assert options[:signing_salt] == "runtime-signing-salt"
    assert options[:encryption_salt] == "runtime-encryption-salt"
  end

  test "session options fall back to application config" do
    System.delete_env(@signing_env)
    System.delete_env(@encryption_env)
    Application.put_env(:backfill_app, :signing_salt, "config-signing-salt")
    Application.put_env(:backfill_app, :encryption_salt, "config-encryption-salt")

    options = BackfillWeb.Endpoint.session_options()

    assert options[:signing_salt] == "config-signing-salt"
    assert options[:encryption_salt] == "config-encryption-salt"
  end

  test "session options raise when salts are not configured" do
    System.delete_env(@signing_env)
    System.delete_env(@encryption_env)
    Application.delete_env(:backfill_app, :signing_salt)
    Application.delete_env(:backfill_app, :encryption_salt)

    assert_raise RuntimeError, ~r/BACKFILL_SESSION_SIGNING_SALT/, fn ->
      BackfillWeb.Endpoint.session_options()
    end
  end

  test "production env example includes required session salt placeholders" do
    env_example = File.read!(Path.expand("../../../../ops/.env.example", __DIR__))

    assert env_example =~ "#{@signing_env}="
    assert env_example =~ "#{@encryption_env}="
  end

  test "request log level suppresses health checks" do
    assert BackfillWeb.Endpoint.log_level(%Plug.Conn{path_info: ["health"]}) == false
    assert BackfillWeb.Endpoint.log_level(%Plug.Conn{path_info: ["ready"]}) == false
    assert BackfillWeb.Endpoint.log_level(%Plug.Conn{path_info: ["api", "invoices"]}) == :info
  end

  defp restore_env(key, nil), do: System.delete_env(key)
  defp restore_env(key, value), do: System.put_env(key, value)

  defp restore_config(key, nil), do: Application.delete_env(:backfill_app, key)
  defp restore_config(key, value), do: Application.put_env(:backfill_app, key, value)
end
