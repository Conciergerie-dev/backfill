import Config

# Note: config/runtime.exs is recommended for production configuration

# Do not print debug messages in production
config :logger, level: :info

# Write provider-neutral structured JSON to standard output
config :logger, :default_handler, formatter: {BackfillWeb.LogFormatter, metadata: :all}

# Configures the endpoint
config :backfill_app, BackfillWeb.Endpoint,
  url: [host: "example.com", port: 80],
  cache_static_manifest: "priv/static/cache_manifest.json"

# Configures Swoosh API Client
config :swoosh, :api_client, Swoosh.ApiClient.Req

# Disable Swoosh Local Memory Storage
config :swoosh, local: false
