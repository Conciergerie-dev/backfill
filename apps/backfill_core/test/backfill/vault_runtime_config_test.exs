# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.VaultRuntimeConfigTest do
  use ExUnit.Case, async: false

  alias Backfill.Test.RuntimeConfiguredVault
  alias Backfill.Vault
  alias Cloak.Ciphers.AES.GCM, as: AESGCM

  @repo_root Path.expand("../../../..", __DIR__)
  @runtime_config Path.join(@repo_root, "config/runtime.exs")
  @compile_config Path.join(@repo_root, "config/config.exs")
  @dockerfile Path.join(@repo_root, "Dockerfile")
  @smtp_env ~w(SMTP_HOST SMTP_PORT SMTP_SECURITY SMTP_USERNAME SMTP_PASSWORD)
  @runtime_env %{
    "CREDENTIALS_KEY" => Base.encode64(:binary.copy(<<42>>, 32)),
    "DATABASE_URL" => "ecto://backfill:backfill@localhost/backfill_runtime_config_test",
    "DATABASE_SSL" => "false",
    "ALLOW_INSECURE_DATABASE_SSL" => "true",
    "BACKFILL_RELEASE_DIGEST" => "sha256:runtime-config-test",
    "STORAGE_BACKEND" => "local",
    "SECRET_KEY_BASE" => String.duplicate("s", 64),
    "BACKFILL_SESSION_SIGNING_SALT" => "runtime-signing-salt",
    "BACKFILL_SESSION_ENCRYPTION_SALT" => "runtime-encryption-salt",
    "BACKFILL_PUBLIC_URL" => "https://runtime-config.test",
    "POSTMARK_API_KEY" => "postmark-test-runtime-config",
    "BACKFILL_MAIL_FROM" => "books@example.com"
  }
  @retired_env ~w(
    BACKFILL_RUNTIME_PROFILE
    CONTROL_DATABASE_URL
    CONTROL_SECRET_ENCRYPTION_KEY
    DEPLOYMENT_ID
    DEPLOYMENT_KIND
    FLY_API_TOKEN
    LEDGERCI_ATTESTATION_PRIVATE_KEY
    LEDGERCI_ATTESTATION_PUBLIC_KEYS
    LEDGERCI_CLOSE_ARCHIVE_AGE_IDENTITY
    LEDGERCI_CLOSE_ARCHIVE_SIGNING_PRIVATE_KEY
    LEDGERCI_CLOSE_ARCHIVE_SPACES_ACCESS_KEY
    LEDGERCI_CLOSE_ARCHIVE_SPACES_SECRET_KEY
    LEDGERCI_RESULT_INGEST_TOKEN
    LEDGERCI_RUNNER_IMAGE
    NEON_API_KEY
    TIER
  )

  setup do
    keys =
      Map.keys(@runtime_env) ++
        @retired_env ++ @smtp_env ++ ["SENTRY_DSN", "POOL_SIZE"]

    original_env = Map.new(keys, &{&1, System.get_env(&1)})

    Enum.each(@runtime_env, fn {key, value} -> System.put_env(key, value) end)
    Enum.each(@retired_env ++ @smtp_env, &System.delete_env/1)
    System.delete_env("SENTRY_DSN")

    on_exit(fn ->
      Enum.each(original_env, fn
        {key, nil} -> System.delete_env(key)
        {key, value} -> System.put_env(key, value)
      end)

      Application.delete_env(:backfill_core, RuntimeConfiguredVault)
    end)

    :ok
  end

  test "production runtime key configures a booted vault and round-trips ciphertext" do
    key = :crypto.strong_rand_bytes(32)
    System.put_env("CREDENTIALS_KEY", Base.encode64(key))

    vault_config =
      @runtime_config
      |> Config.Reader.read!(env: :prod)
      |> Keyword.fetch!(:backfill_core)
      |> Keyword.fetch!(Vault)

    [{:default, {AESGCM, cipher_options}}] =
      Keyword.fetch!(vault_config, :ciphers)

    assert Keyword.fetch!(cipher_options, :key) == key
    assert Keyword.fetch!(cipher_options, :tag) == "AES.GCM.V2"

    Application.put_env(:backfill_core, RuntimeConfiguredVault, vault_config)
    start_supervised!(RuntimeConfiguredVault)

    plaintext = "runtime-configured secret"
    assert {:ok, ciphertext} = RuntimeConfiguredVault.encrypt(plaintext)
    refute ciphertext == plaintext
    assert {:ok, ^plaintext} = RuntimeConfiguredVault.decrypt(ciphertext)
  end

  test "the test vault derives a stable, separate key at startup for each credentials key" do
    config = Config.Reader.read!(@compile_config, env: :test)[:backfill_core][Vault]
    runtime_marker_only? = config == [ciphers: :derive_test_key]
    assert runtime_marker_only?

    test_key_fingerprint = fn ->
      {:ok, initialized} = Vault.init(config)
      [default: {AESGCM, opts}] = Keyword.fetch!(initialized, :ciphers)
      key = Keyword.fetch!(opts, :key)
      assert byte_size(key) == 32
      :crypto.hash(:sha256, key)
    end

    seed = :crypto.strong_rand_bytes(32)
    System.put_env("CREDENTIALS_KEY", Base.encode64(seed))

    fingerprint = test_key_fingerprint.()
    assert test_key_fingerprint.() == fingerprint
    refute :crypto.hash(:sha256, seed) == fingerprint

    System.put_env("CREDENTIALS_KEY", Base.encode64(:crypto.strong_rand_bytes(32)))
    refute test_key_fingerprint.() == fingerprint
  end

  test "the test vault requires a valid credentials key at startup" do
    config = Config.Reader.read!(@compile_config, env: :test)[:backfill_core][Vault]
    System.delete_env("CREDENTIALS_KEY")

    assert_raise RuntimeError, ~r/CREDENTIALS_KEY/, fn ->
      Vault.init(config)
    end

    for invalid <- ["bad base64", Base.encode64("too short")] do
      System.put_env("CREDENTIALS_KEY", invalid)

      assert_raise RuntimeError, ~r/CREDENTIALS_KEY/, fn ->
        Vault.init(config)
      end
    end
  end

  test "standard production boot has no control-plane or remote-runner credentials" do
    System.put_env("CREDENTIALS_KEY", Base.encode64(:crypto.strong_rand_bytes(32)))

    config = Config.Reader.read!(@runtime_config, env: :prod)

    assert config |> Keyword.fetch!(:backfill_core) |> Keyword.fetch!(Backfill.Repo)
    refute Keyword.has_key?(config, :backfill_control)

    source = File.read!(@runtime_config)

    for retired <- @retired_env do
      refute source =~ retired
    end
  end

  test "blank pool size uses the production default and an explicit size overrides it" do
    for {value, size} <- [{"", 10}, {"5", 5}] do
      System.put_env("POOL_SIZE", value)
      config = Config.Reader.read!(@runtime_config, env: :prod)
      assert config[:backfill_core][Backfill.Repo][:pool_size] == size
    end
  end

  test "production mail is optional and configured Postmark remains available" do
    System.delete_env("POSTMARK_API_KEY")

    config = Config.Reader.read!(@runtime_config, env: :prod)
    mailer = config |> Keyword.fetch!(:backfill_core) |> Keyword.fetch!(Backfill.Mailer)
    assert mailer[:adapter] == Backfill.MailDelivery.DisabledAdapter

    System.put_env("POSTMARK_API_KEY", "optional-postmark-test-key")
    config = Config.Reader.read!(@runtime_config, env: :prod)
    mailer = config |> Keyword.fetch!(:backfill_core) |> Keyword.fetch!(Backfill.Mailer)
    assert mailer[:adapter] == Swoosh.Adapters.Postmark
    assert mailer[:api_key] == "optional-postmark-test-key"
  end

  test "SMTP uses verified STARTTLS or implicit TLS and accepts an authenticated relay" do
    System.delete_env("POSTMARK_API_KEY")
    System.put_env("SMTP_HOST", "smtp.example.com")
    System.put_env("SMTP_USERNAME", "sender")
    System.put_env("SMTP_PASSWORD", "example")

    for {security, port, key} <- [{"starttls", 587, :tls_options}, {"tls", 465, :sockopts}] do
      System.put_env("SMTP_SECURITY", security)
      mailer = Config.Reader.read!(@runtime_config, env: :prod)[:backfill_core][Backfill.Mailer]
      assert mailer[:adapter] == Swoosh.Adapters.SMTP
      assert mailer[:relay] == "smtp.example.com"
      assert mailer[:port] == port
      assert mailer[:tls] == if(security == "tls", do: :never, else: :always)
      assert mailer[:ssl] == if(security == "tls", do: true)
      assert mailer[:auth] == :always
      assert mailer[key][:verify] == :verify_peer
      assert mailer[key][:server_name_indication] == ~c"smtp.example.com"
    end
  end

  test "production runtime rejects a malformed vault key" do
    System.put_env("CREDENTIALS_KEY", Base.encode64("not-32-bytes"))

    assert_raise RuntimeError,
                 ~r/CREDENTIALS_KEY must be a valid Base64-encoded 32-byte value/,
                 fn ->
                   Config.Reader.read!(@runtime_config, env: :prod)
                 end
  end

  test "production accepts only the supported ciphertext format with no mode setting" do
    key = :crypto.strong_rand_bytes(32)
    System.put_env("CREDENTIALS_KEY", Base.encode64(key))
    config = Config.Reader.read!(@runtime_config, env: :prod)
    vault_config = config |> Keyword.fetch!(:backfill_core) |> Keyword.fetch!(Vault)
    Application.put_env(:backfill_core, RuntimeConfiguredVault, vault_config)
    start_supervised!(RuntimeConfiguredVault)

    {:ok, old_ciphertext} = AESGCM.encrypt("legacy", tag: "AES.GCM.V1", key: key)
    assert {:error, _} = RuntimeConfiguredVault.decrypt(old_ciphertext)
    assert {:ok, ciphertext} = RuntimeConfiguredVault.encrypt("current")
    assert {:ok, "current"} = RuntimeConfiguredVault.decrypt(ciphertext)
  end

  test "development and test builds omit endpoint secrets and read the seed at startup" do
    System.delete_env("CREDENTIALS_KEY")

    for environment <- [:dev, :test] do
      compile_config = Config.Reader.read!(@compile_config, env: environment)
      endpoint = compile_config[:backfill_app][BackfillWeb.Endpoint]
      refute Keyword.has_key?(endpoint, :secret_key_base)

      if environment == :dev do
        refute Keyword.has_key?(compile_config[:backfill_core], Vault)
      end

      assert_raise RuntimeError, ~r/CREDENTIALS_KEY/, fn ->
        Config.Reader.read!(@runtime_config, env: environment)
      end
    end
  end

  test "endpoint keys are stable for one seed and isolated by environment and purpose" do
    endpoint_fingerprint = fn environment ->
      config = Config.Reader.read!(@runtime_config, env: environment)
      key = Keyword.fetch!(config[:backfill_app][BackfillWeb.Endpoint], :secret_key_base)
      assert byte_size(key) >= 64
      :crypto.hash(:sha256, key)
    end

    seed = :crypto.strong_rand_bytes(32)
    System.put_env("CREDENTIALS_KEY", Base.encode64(seed))

    dev = endpoint_fingerprint.(:dev)
    test_key = endpoint_fingerprint.(:test)
    assert endpoint_fingerprint.(:dev) == dev
    assert endpoint_fingerprint.(:test) == test_key
    refute dev == test_key

    config = Config.Reader.read!(@runtime_config, env: :dev)
    [default: {AESGCM, opts}] = config[:backfill_core][Vault][:ciphers]
    vault_fingerprint = :crypto.hash(:sha256, Base.encode64(Keyword.fetch!(opts, :key)))
    assert :crypto.hash(:sha256, Base.encode64(seed)) == vault_fingerprint
    refute vault_fingerprint in [dev, test_key]

    System.put_env("CREDENTIALS_KEY", Base.encode64(:crypto.strong_rand_bytes(32)))
    refute endpoint_fingerprint.(:dev) == dev
    refute endpoint_fingerprint.(:test) == test_key
  end

  test "production disables external telemetry without a nonblank DSN" do
    for dsn <- [nil, "", "  "] do
      if dsn, do: System.put_env("SENTRY_DSN", dsn), else: System.delete_env("SENTRY_DSN")
      config = Config.Reader.read!(@runtime_config, env: :prod)
      assert config[:sentry][:dsn] == nil
      assert config[:sentry][:integrations] == []
      refute config[:sentry][:enable_logs]
      assert config[:opentelemetry][:span_processor] == :undefined
      assert config[:opentelemetry][:sampler] == {:always_off, %{}}
    end
  end

  test "an explicit DSN enables the optional Sentry integration" do
    System.put_env("SENTRY_DSN", "https://public@example.com/1")
    config = Config.Reader.read!(@runtime_config, env: :prod)
    assert config[:sentry][:dsn] == "https://public@example.com/1"
    assert config[:sentry][:integrations][:oban][:capture_errors]
    assert config[:opentelemetry][:span_processor] == {Sentry.OpenTelemetry.SpanProcessor, []}
  end

  test "production compile config and image contain no vault key" do
    compile_config = Config.Reader.read!(@compile_config, env: :prod)

    refute compile_config
           |> Keyword.fetch!(:backfill_core)
           |> Keyword.has_key?(Vault)

    refute File.read!(@dockerfile) =~ "CREDENTIALS_KEY="
  end
end
