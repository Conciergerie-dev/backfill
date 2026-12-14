import Config

foundation = System.fetch_env!("BACKFILL_PATH") |> Path.expand()

foundation
|> Path.join("config/config.exs")
|> Config.Reader.read!(env: config_env(), target: config_target())
|> Keyword.drop([:backfill_app, :esbuild, :tailwind, :sentry])
|> Keyword.update!(
  :backfill_core,
  &Keyword.drop(&1, [Backfill.Repo, Backfill.Connectors.Registry])
)
|> Enum.each(fn {app, settings} -> config app, settings end)
