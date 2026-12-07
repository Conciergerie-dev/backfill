[
  import_deps: [:ecto, :ecto_sql, :phoenix],
  subdirectories: ["apps/*", "priv/*/migrations"],
  plugins: [Phoenix.LiveView.HTMLFormatter],
  inputs: [
    "*.{heex,ex,exs}",
    "{config,lib,test}/**/*.{heex,ex,exs}",
    "priv/*/seeds.exs",
    "packages/connector-sdk/mix.exs",
    "packages/connector-sdk/{lib,test}/**/*.{ex,exs}"
  ]
]
