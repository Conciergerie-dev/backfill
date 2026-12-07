import Config

foundation = System.fetch_env!("BACKFILL_PATH") |> Path.expand()
connector = System.fetch_env!("BACKFILL_CONNECTOR_PATH") |> Path.expand()
import_config Path.join(foundation, "config/config.exs")

# The dependency list and this explicit selection are separate. Adding a package
# to mix.exs never grants it execution merely because its modules are available.
package_files =
  ["mix.exs", "lib/**/*.ex", "priv/**/*"]
  |> Enum.flat_map(&Path.wildcard(Path.join(connector, &1)))
  |> Enum.filter(&File.regular?/1)
  |> Enum.sort()

package_digest =
  package_files
  |> Enum.map(fn path -> [Path.relative_to(path, connector), 0, File.read!(path), 0] end)
  |> then(&:crypto.hash(:sha256, &1))
  |> Base.encode16(case: :lower)

config :backfill_core, Backfill.Connectors.Registry, [
  {ExampleBank, package_digest: package_digest, source_revision: "example-bank-0.1.0"}
]

config :backfill_core, :connector_host_release, System.fetch_env!("BACKFILL_REVISION")

# The consuming instance owns database location independently of the foundation.
if port = System.get_env("DB_PORT") do
  config :backfill_core, Backfill.Repo, port: String.to_integer(port)
end
