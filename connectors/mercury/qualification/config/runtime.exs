import Config

foundation = System.fetch_env!("BACKFILL_PATH") |> Path.expand()
connector = System.fetch_env!("BACKFILL_CONNECTOR_PATH") |> Path.expand()

# The disposable database and revision change on each qualification run.
test_config = Config.Reader.read!(Path.join(foundation, "config/config.exs"), env: :test)
config :backfill_core, Backfill.Repo, Keyword.fetch!(test_config[:backfill_core], Backfill.Repo)

package_digest =
  ["mix.exs", "lib/**/*.ex", "priv/**/*"]
  |> Enum.flat_map(&Path.wildcard(Path.join(connector, &1)))
  |> Enum.filter(&File.regular?/1)
  |> Enum.sort()
  |> Enum.map(fn path -> [Path.relative_to(path, connector), 0, File.read!(path), 0] end)
  |> then(&:crypto.hash(:sha256, &1))
  |> Base.encode16(case: :lower)

config :backfill_core, Backfill.Connectors.Registry, [
  {BackfillMercury.Connector,
   package_digest: package_digest, source_revision: "mercury-qualification-" <> package_digest}
]

config :backfill_core, :connector_host_release, System.fetch_env!("BACKFILL_REVISION")
