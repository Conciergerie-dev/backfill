import Config

# Compose represents unset optional providers as empty strings.
for name <-
      ~w(POSTMARK_API_KEY BACKFILL_MAIL_FROM SENTRY_DSN ANTHROPIC_API_KEY MISTRAL_API_KEY MISTRAL_BASE_URL MISTRAL_OCR_MODEL STRIPE_API_KEY STRIPE_PUBLISHABLE_KEY STRIPE_PLATFORM_WEBHOOK_SECRET STRIPE_BILLING_WEBHOOK_SECRET) do
  if System.get_env(name) == "", do: System.delete_env(name)
end

config :backfill, Backfill.MistralClient,
  base_url: System.get_env("MISTRAL_BASE_URL"),
  model: System.get_env("MISTRAL_OCR_MODEL")

# Only override primary_tenant_id if the env var is explicitly set
# This allows dev.exs to set a default for local development
if primary_tenant_id = System.get_env("PRIMARY_TENANT_ID") do
  config :backfill_app, primary_tenant_id: primary_tenant_id
end

if trusted_proxy_cidrs = System.get_env("TRUSTED_PROXY_CIDRS") do
  config :backfill_app, trusted_proxy_cidrs: trusted_proxy_cidrs
end

# Stripe (Platform)
# Single API key used for Financial Connections, Billing, and all Stripe operations.
# Configure via environment variables:
#   STRIPE_API_KEY - Stripe secret key (sk_live_* or sk_test_*)
#   STRIPE_PUBLISHABLE_KEY - Stripe publishable key (pk_live_* or pk_test_*)
#   STRIPE_BILLING_WEBHOOK_SECRET - Webhook signing secret for /webhooks/billing
#   STRIPE_PLATFORM_WEBHOOK_SECRET - Webhook signing secret for platform FC webhooks
#   STRIPE_PAYMENT_COLLECTION_ENABLED - Enables host-owned invoice checkout links
#   STRIPE_PAYMENT_LINK_EXPIRY_DAYS - Expiry window for host-owned invoice links
#
# Stripe bank connections and payment collection are optional,
# and hosted invoice payment collection is explicitly feature-gated by
# STRIPE_PAYMENT_COLLECTION_ENABLED, so prod boot does not hard-require these.
if System.get_env("STRIPE_API_KEY") do
  stripe_api_key = System.get_env("STRIPE_API_KEY")

  config :backfill_core,
    stripe_api_key: stripe_api_key,
    stripe_publishable_key: System.get_env("STRIPE_PUBLISHABLE_KEY"),
    # Hosted invoice payment webhooks
    stripe_billing_webhook_secret: System.get_env("STRIPE_BILLING_WEBHOOK_SECRET"),
    stripe_platform_webhook_secret: System.get_env("STRIPE_PLATFORM_WEBHOOK_SECRET"),
    stripe_payment_collection_enabled: System.get_env("STRIPE_PAYMENT_COLLECTION_ENABLED"),
    stripe_payment_link_expiry_days: System.get_env("STRIPE_PAYMENT_LINK_EXPIRY_DAYS")
end

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/backfill start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
# An empty optional Compose setting must behave like an unset DSN.
sentry_dsn = String.trim(System.get_env("SENTRY_DSN") || "")

if sentry_dsn != "" and config_env() != :test do
  config :sentry,
    dsn: sentry_dsn,
    release: System.get_env("SENTRY_RELEASE"),
    traces_sampler: {BackfillWeb.SentryTracesSampler, :sample},
    integrations: [
      oban: [
        capture_errors: true,
        should_report_error_callback: &BackfillWeb.SentryReporting.report_oban_error?/2,
        cron: [enabled: true]
      ]
    ]

  config :opentelemetry,
    span_processor: {Sentry.OpenTelemetry.SpanProcessor, []},
    sampler: {Sentry.OpenTelemetry.Sampler, []},
    traces_exporter: :none
else
  config :sentry, dsn: nil, integrations: [], enable_logs: false

  config :opentelemetry,
    span_processor: :undefined,
    sampler: {:always_off, %{}},
    traces_exporter: :none
end

if System.get_env("PHX_SERVER") do
  config :backfill_app, BackfillWeb.Endpoint, server: true
end

# Storage backend
storage_backend =
  case System.get_env("STORAGE_BACKEND") do
    "local" -> :local
    "s3" -> :s3
    nil -> :local
    other -> raise("Unsupported STORAGE_BACKEND=#{inspect(other)}")
  end

config :backfill_core,
  storage_backend: storage_backend,
  local_storage_path: System.get_env("LOCAL_STORAGE_PATH") || "var/storage"

config :backfill_core, :csv_export_base_dir, System.get_env("CSV_EXPORTS_PATH") || "var/exports"

if config_env() in [:dev, :test] do
  seed = Backfill.Vault.CipherConfig.decode_key!(System.get_env("CREDENTIALS_KEY"))
  purpose = "backfill:phoenix_endpoint:#{config_env()}:v1"

  config :backfill_app, BackfillWeb.Endpoint,
    secret_key_base: Base.encode64(:crypto.mac(:hmac, :sha512, seed, purpose))

  if config_env() == :dev do
    config :backfill_core, Backfill.Vault,
      ciphers: [default: {Cloak.Ciphers.AES.GCM, tag: "AES.GCM.V2", key: seed}]
  end
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  # The release launcher already identifies its command. Server processes use
  # application credentials; eval commands retain their maintenance connection.
  database_url =
    if System.get_env("RELEASE_COMMAND") in ["start", "start_iex", "daemon", "daemon_iex"] do
      Backfill.Release.Configuration.server_database_url(
        database_url,
        System.get_env("BACKFILL_APP_DATABASE_PASSWORD")
      )
    else
      database_url
    end

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []
  cloud_sql_socket_dir = System.get_env("CLOUD_SQL_SOCKET_DIR")
  db_ssl_env = System.get_env("DATABASE_SSL") || System.get_env("DB_SSL")
  allow_insecure_db_ssl = System.get_env("ALLOW_INSECURE_DATABASE_SSL") in ~w(true 1)

  db_ssl =
    cond do
      cloud_sql_socket_dir ->
        db_ssl_env in ~w(true 1)

      db_ssl_env in ~w(false 0) and allow_insecure_db_ssl ->
        false

      db_ssl_env in ~w(false 0) ->
        raise """
        DATABASE_SSL=false is not allowed for TCP production database connections.
        Use CLOUD_SQL_SOCKET_DIR for trusted Unix-socket connections, or set
        ALLOW_INSECURE_DATABASE_SSL=true only for an explicitly reviewed private network.
        """

      true ->
        true
    end

  db_ssl_ca_cert_path = System.get_env("DATABASE_SSL_CA_CERT_PATH")

  pool_size =
    case System.get_env("POOL_SIZE") do
      value when value in [nil, ""] -> 10
      value -> String.to_integer(value)
    end

  repo_opts = [
    url: database_url,
    pool_size: pool_size,
    socket_options: maybe_ipv6,
    # Ping idle connections every 60s to detect stale sockets before they're
    # handed out. Prevents "tcp send: closed" errors when Cloud SQL or the
    # proxy silently closes connections that have been idle too long.
    idle_interval: 60_000
  ]

  repo_opts =
    if db_ssl do
      db_host = URI.parse(database_url).host

      ssl_options =
        if db_host do
          [
            verify: :verify_peer,
            server_name_indication: String.to_charlist(db_host),
            customize_hostname_check: [
              match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
            ]
          ]
        else
          [
            verify: :verify_peer,
            customize_hostname_check: [
              match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
            ]
          ]
        end

      ssl_options =
        if db_ssl_ca_cert_path do
          Keyword.put(ssl_options, :cacertfile, db_ssl_ca_cert_path)
        else
          Keyword.put(ssl_options, :cacerts, :public_key.cacerts_get())
        end

      Keyword.put(repo_opts, :ssl, ssl_options)
    else
      repo_opts
    end

  # Cloud Run exposes Cloud SQL via Unix socket at /cloudsql/INSTANCE_CONNECTION_NAME
  repo_opts =
    if cloud_sql_socket_dir do
      Keyword.put(repo_opts, :socket_dir, cloud_sql_socket_dir)
    else
      repo_opts
    end

  config :backfill_core, Backfill.Repo, repo_opts

  required_env = fn env_key, remediation ->
    case System.get_env(env_key) do
      value when is_binary(value) ->
        value = String.trim(value)
        if value == "", do: nil, else: value

      _ ->
        nil
    end ||
      raise """
      environment variable #{env_key} is missing.
      #{remediation}
      """
  end

  unless System.get_env("BACKFILL_RELEASE_DIGEST") do
    identity_path = Path.expand("../../release.sha256", Application.app_dir(:backfill_core))

    case File.read(identity_path) do
      {:ok, digest} ->
        System.put_env("BACKFILL_RELEASE_DIGEST", String.trim(digest))

      {:error, _} ->
        raise "Release identity missing; build with mix release or supply BACKFILL_RELEASE_DIGEST."
    end
  end

  config :backfill_core, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  credentials_key =
    required_env.("CREDENTIALS_KEY", "Generate one with: openssl rand -base64 32")

  vault_ciphers = Backfill.Vault.CipherConfig.build!(credentials_key)

  config :backfill_core, Backfill.Vault, ciphers: vault_ciphers

  secret_key_base = required_env.("SECRET_KEY_BASE", "Generate one with: mix phx.gen.secret")

  session_signing_salt =
    required_env.(
      "BACKFILL_SESSION_SIGNING_SALT",
      "Generate one with: openssl rand -base64 32"
    )

  session_encryption_salt =
    required_env.(
      "BACKFILL_SESSION_ENCRYPTION_SALT",
      "Generate one with: openssl rand -base64 32"
    )

  origin =
    "BACKFILL_PUBLIC_URL"
    |> required_env.(
      "Set the complete origin, e.g. http://localhost:4000 or https://books.example.com."
    )
    |> Backfill.Release.Configuration.public_url!()

  if byte_size(secret_key_base) < 64 do
    raise "SECRET_KEY_BASE must contain at least 64 bytes; generate with openssl rand -base64 64"
  end

  port = String.to_integer(System.get_env("PORT") || "4000")

  config :backfill_app,
    signing_salt: session_signing_salt,
    encryption_salt: session_encryption_salt

  config :backfill_app, BackfillWeb.Endpoint,
    url: [host: origin.host, port: origin.port, scheme: origin.scheme],
    http: [ip: {0, 0, 0, 0}, port: port],
    secret_key_base: secret_key_base,
    check_origin: [URI.to_string(origin)]

  # Mail is optional: manual bookkeeping and local recovery need no provider.
  postmark = System.get_env("POSTMARK_API_KEY")
  relay = System.get_env("SMTP_HOST")

  cond do
    postmark not in [nil, ""] ->
      required_env.(
        "BACKFILL_MAIL_FROM",
        "Set a sender address verified by your Postmark account."
      )

      config :backfill_core, Backfill.Mailer, adapter: Swoosh.Adapters.Postmark, api_key: postmark

    relay not in [nil, ""] ->
      required_env.("BACKFILL_MAIL_FROM", "Set a sender address accepted by the SMTP relay.")
      user = System.get_env("SMTP_USERNAME")
      password = System.get_env("SMTP_PASSWORD")

      auth =
        case {user in [nil, ""], password in [nil, ""]} do
          {true, true} -> [auth: :never]
          {false, false} -> [auth: :always, username: user, password: password]
          _ -> raise "SMTP_USERNAME and SMTP_PASSWORD must be configured together"
        end

      tls_options = [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        server_name_indication: String.to_charlist(relay),
        customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
      ]

      {default_port, transport} =
        case System.get_env("SMTP_SECURITY") do
          security when security in [nil, "", "starttls"] ->
            {587, [tls: :always, tls_options: tls_options]}

          "tls" ->
            {465, [ssl: true, tls: :never, sockopts: tls_options]}

          _ ->
            raise "SMTP_SECURITY must be starttls or tls"
        end

      port =
        case System.get_env("SMTP_PORT") do
          value when value in [nil, ""] -> default_port
          value -> String.to_integer(value)
        end

      config :backfill_core,
             Backfill.Mailer,
             [adapter: Swoosh.Adapters.SMTP, relay: relay, port: port, no_mx_lookups: true] ++
               auth ++ transport

    true ->
      config :backfill_core, Backfill.Mailer, adapter: Backfill.MailDelivery.DisabledAdapter
  end
end
