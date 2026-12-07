# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Registry do
  @moduledoc """
  Explicit registration for reviewed native connector release dependencies.

      config :backfill_core, Backfill.Connectors.Registry, [
        {MyCompany.Connector,
         package_digest: "<SHA-256 of selected package artifact>",
         source_revision: "<pinned Git revision or Hex version>"}
      ]

  Merely installing a dependency does not register it. Preflight validates the
  contract before returning registrations. Identity includes actual compiled code
  and the operator-selected package artifact; version labels alone are insufficient.
  Only banking imports are qualified by the initial host adapter.

  Release assemblies must set `BACKFILL_RELEASE_DIGEST` or application configuration
  `:connector_host_release` to their immutable foundation revision/artifact.
  The development fallback `"unversioned"` does not establish release qualification.
  """

  alias Backfill.Connectors.{Contract, DescriptorValidation, Error, Registration}
  alias Backfill.Platform.ConnectorSettingsSchema

  @required_callbacks [
    descriptor: 0,
    test_connection: 1,
    prepare_stream: 2,
    fetch_page: 4,
    normalize: 3
  ]

  @spec configured() :: {:ok, %{String.t() => Registration.t()}} | {:error, String.t()}
  def configured do
    :backfill_core
    |> Application.get_env(__MODULE__, [])
    |> build()
  end

  @spec build(list(), keyword()) ::
          {:ok, %{String.t() => Registration.t()}} | {:error, String.t()}
  def build(entries, opts \\ [])

  def build(entries, opts) when is_list(entries) do
    host_version =
      Keyword.get(opts, :host_version, to_string(Application.spec(:backfill_core, :vsn)))

    Enum.reduce_while(entries, {:ok, %{}}, fn entry, {:ok, registry} ->
      with {:ok, registration} <- register(entry, host_version, opts),
           false <- Map.has_key?(registry, registration.descriptor.key) do
        {:cont, {:ok, Map.put(registry, registration.descriptor.key, registration)}}
      else
        true -> {:halt, {:error, "duplicate native connector key"}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  def build(_entries, _opts), do: {:error, "native connector registration must be a list"}

  @spec fetch(map(), String.t()) :: {:ok, Registration.t()} | {:error, String.t()}
  def fetch(registry, key) do
    case Map.fetch(registry, key) do
      {:ok, registration} -> {:ok, registration}
      :error -> {:error, "native connector #{inspect(key)} is not registered"}
    end
  end

  @spec validate_settings(Registration.t(), map()) :: :ok | {:error, Error.t()}
  def validate_settings(%Registration{} = registration, settings) when is_map(settings) do
    case ConnectorSettingsSchema.validate(registration.descriptor.settings_schema, settings) do
      :ok ->
        validate_provider_settings(registration.module, settings)

      {:error, errors} ->
        {:error,
         %Error{
           kind: :invalid_config,
           message: "Connector settings do not match the declared schema",
           details: %{"fields" => Map.keys(errors)}
         }}
    end
  catch
    _kind, _reason ->
      {:error, %Error{kind: :invalid_config, message: "Connector settings are not supported"}}
  end

  def validate_settings(_registration, _settings),
    do: {:error, %Error{kind: :invalid_config, message: "Connector settings must be an object"}}

  defp validate_provider_settings(module, settings) do
    result =
      if function_exported?(module, :validate_settings, 1),
        do: module.validate_settings(settings),
        else: :ok

    case result do
      :ok ->
        :ok

      _invalid ->
        {:error, %Error{kind: :invalid_config, message: "Connector settings are not supported"}}
    end
  end

  defp register({module, package}, host_version, opts)
       when is_atom(module) and is_list(package) do
    with :ok <- validate_module(module),
         :ok <- validate_package(package),
         descriptor <- module.descriptor(),
         :ok <-
           DescriptorValidation.validate(
             descriptor,
             host_version,
             Keyword.get(opts, :supported_types, ~w(bank_account bank_transaction))
           ),
         :ok <- validate_optional_callbacks(module, descriptor),
         {:ok, module_digest} <- module_digest(module) do
      identity = %{
        "connector_key" => descriptor.key,
        "module" => Atom.to_string(module),
        "package" => descriptor.package,
        "package_version" => descriptor.version,
        "package_digest" => Keyword.fetch!(package, :package_digest),
        "source_revision" => Keyword.fetch!(package, :source_revision),
        "module_digest" => module_digest,
        "contract_version" => descriptor.contract_version,
        "host_version" => host_version,
        "host_release" =>
          Keyword.get(opts, :host_revision) || System.get_env("BACKFILL_RELEASE_DIGEST") ||
            Application.get_env(:backfill_core, :connector_host_release) || "unversioned",
        "descriptor_digest" => digest(descriptor)
      }

      {:ok,
       %Registration{
         module: module,
         descriptor: descriptor,
         identity: Map.put(identity, "digest", digest(identity))
       }}
    end
  end

  defp register(_entry, _host_version, _opts),
    do:
      {:error,
       "each registration must be {Module, package_digest: sha256, source_revision: revision}"}

  defp validate_module(module) do
    cond do
      not Code.ensure_loaded?(module) ->
        {:error, "native connector module #{inspect(module)} is not available in the release"}

      Contract not in List.flatten(
        Keyword.get_values(module.module_info(:attributes), :behaviour)
      ) ->
        {:error,
         "native connector #{inspect(module)} must implement Backfill.Connectors.Contract"}

      not Enum.all?(@required_callbacks, fn {name, arity} ->
        function_exported?(module, name, arity)
      end) ->
        {:error, "native connector #{inspect(module)} is missing required contract callbacks"}

      true ->
        :ok
    end
  end

  defp validate_package(package) do
    checksum = Keyword.get(package, :package_digest)
    revision = Keyword.get(package, :source_revision)

    cond do
      not is_binary(checksum) or not Regex.match?(~r/^[a-f0-9]{64}$/, checksum) ->
        {:error,
         "package_digest must be a lowercase SHA-256 checksum of the selected package artifact"}

      not is_binary(revision) or String.trim(revision) == "" ->
        {:error, "source_revision must identify the pinned package source"}

      true ->
        :ok
    end
  end

  defp validate_optional_callbacks(module, descriptor) do
    if :discover_options in descriptor.capabilities and
         not function_exported?(module, :discover_options, 3),
       do: {:error, "declared :discover_options capability requires discover_options/3"},
       else: :ok
  end

  defp module_digest(module) do
    case :code.get_object_code(module) do
      {^module, binary, _filename} ->
        {:ok, Base.encode16(:crypto.hash(:sha256, binary), case: :lower)}

      :error ->
        {:error, "cannot fingerprint compiled connector #{inspect(module)}"}
    end
  end

  defp digest(value) do
    value
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end
end
