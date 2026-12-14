# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.RegistryTest do
  use ExUnit.Case, async: true

  alias Backfill.Connectors.{DescriptorValidation, Error, Registry, Stream}
  alias Backfill.Test.ContractFixture

  @package [package_digest: String.duplicate("a", 64), source_revision: "fixture-revision-a"]

  test "only explicitly selected modules register, with reproducible artifact and code identity" do
    assert {:ok, %{}} = Registry.build([])
    assert {:ok, registry} = Registry.build([{ContractFixture, @package}])
    assert {:ok, registration} = Registry.fetch(registry, "contract_fixture")
    assert registration.module == ContractFixture
    assert registration.identity["package_digest"] == @package[:package_digest]
    assert registration.identity["source_revision"] == "fixture-revision-a"
    assert registration.identity["module_digest"] =~ ~r/^[a-f0-9]{64}$/
    assert registration.identity["digest"] =~ ~r/^[a-f0-9]{64}$/
    assert {:ok, ^registry} = Registry.build([{ContractFixture, @package}])
    assert {:error, message} = Registry.fetch(registry, "not_installed")
    assert message =~ "not registered"
  end

  test "package content and host release changes alter identity even with unchanged package version" do
    entries = [{ContractFixture, @package}]
    host = [host_version: "0.1.0", host_revision: "foundation-a"]
    other_package = Keyword.put(@package, :package_digest, String.duplicate("b", 64))

    assert {:ok, original} = Registry.build(entries, host)
    assert {:ok, changed_package} = Registry.build([{ContractFixture, other_package}], host)

    assert {:ok, changed_host} =
             Registry.build(entries, Keyword.put(host, :host_version, "0.2.0"))

    assert {:ok, changed_release} =
             Registry.build(entries, Keyword.put(host, :host_revision, "foundation-b"))

    identity = original["contract_fixture"].identity["digest"]
    assert changed_package["contract_fixture"].identity["digest"] != identity
    assert changed_host["contract_fixture"].identity["digest"] != identity
    assert changed_release["contract_fixture"].identity["digest"] != identity
    assert changed_release["contract_fixture"].identity["host_release"] == "foundation-b"
  end

  test "invalid registrations fail preflight rather than silently enabling another implementation" do
    for {entries, expected} <- [
          {[{ContractFixture, @package}, {ContractFixture, @package}], "duplicate"},
          {[{MissingNativeConnector, @package}], "not available"},
          {[{String, @package}], "must implement"},
          {[{ContractFixture, [source_revision: "abc"]}], "package_digest"},
          {[{ContractFixture, [package_digest: String.duplicate("a", 64)]}], "source_revision"},
          {[ContractFixture], "each registration"}
        ] do
      assert {:error, message} = Registry.build(entries)
      assert message =~ expected
    end
  end

  test "settings enforce schema before provider validation and never echo submitted secrets" do
    {:ok, registry} = Registry.build([{ContractFixture, @package}])
    {:ok, registration} = Registry.fetch(registry, "contract_fixture")

    assert :ok = Registry.validate_settings(registration, %{"account" => "source-123"})

    for account <- ["unsupported", "throws", "malformed"] do
      assert {:error,
              %Error{
                kind: :invalid_config,
                message: "Connector settings are not supported",
                details: %{}
              }} = Registry.validate_settings(registration, %{"account" => account})
    end

    assert {:error, %Error{} = error} =
             Registry.validate_settings(registration, %{
               "account" => "source-123",
               "api_token" => "secret-value"
             })

    refute inspect(error) =~ "secret-value"
    assert error.kind == :invalid_config
    assert {:error, %Error{kind: :invalid_config}} = Registry.validate_settings(registration, nil)
  end

  test "rejects incompatible contract/host requirements and unqualified capabilities before dispatch" do
    descriptor = ContractFixture.descriptor()

    for {field, value, expected} <- [
          {:contract_version, 2, "contract major"},
          {:host_requirement, ">= 2.0.0", "does not match"},
          {:host_requirement, "not-a-version", "semantic versions"},
          {:version, %{}, "version strings"},
          {:capabilities, [:poll, :webhook], "unsupported capability"},
          {:auth, :oauth, "authentication"},
          {:auth_header, :basic, "auth_header"},
          {:canonical_types, ["invoice"], "supported"},
          {:canonical_types, ["bank_account", "bank_account"], "unique"}
        ] do
      assert {:error, message} =
               DescriptorValidation.validate(Map.put(descriptor, field, value), "0.1.0")

      assert message =~ expected
    end
  end

  test "preflight rejects duplicate streams and invalid schedules or cursor versions" do
    descriptor = ContractFixture.descriptor()
    stream = hd(descriptor.streams)

    for streams <- [
          [stream, stream],
          [%{stream | cursor_version: 0}],
          [%{stream | schedule: "every minute"}],
          [%{stream | key: "../arbitrary"}],
          [%Stream{key: "valid", label: "Valid", mode: :webhook}]
        ] do
      assert {:error, _reason} =
               DescriptorValidation.validate(%{descriptor | streams: streams}, "0.1.0")
    end
  end

  test "origins and settings cannot add remote schemas or secret fields" do
    descriptor = ContractFixture.descriptor()

    assert :ok =
             DescriptorValidation.validate(
               %{
                 descriptor
                 | http_origins: ["https://api.example.test"],
                   auth: :api_token,
                   secret_names: ["api_token"]
               },
               "0.1.0"
             )

    for origin <- [
          "http://api.example.test",
          "https://*.example.test",
          "https://api.example.test/path",
          "https://secret@api.example.test"
        ] do
      assert {:error, _reason} =
               DescriptorValidation.validate(%{descriptor | http_origins: [origin]}, "0.1.0")
    end

    schema =
      put_in(
        descriptor.settings_schema,
        ["properties", "account", "$ref"],
        "https://example.test/schema"
      )

    assert {:error, message} =
             DescriptorValidation.validate(%{descriptor | settings_schema: schema}, "0.1.0")

    assert message =~ "remote references"

    secret_schema =
      put_in(descriptor.settings_schema, ["properties", "api_token"], %{"type" => "string"})

    assert {:error, message} =
             DescriptorValidation.validate(
               %{
                 descriptor
                 | settings_schema: secret_schema,
                   auth: :api_token,
                   secret_names: ["api_token"]
               },
               "0.1.0"
             )

    assert message =~ "never settings"
  end

  test "invalid currency/source-unit declarations fail before banking imports" do
    descriptor = ContractFixture.descriptor()
    invalid = %{descriptor | currency_capabilities: %{"amountUnit" => "float"}}
    assert {:error, message} = DescriptorValidation.validate(invalid, "0.1.0")
    assert message =~ "currencyCapabilities"
  end
end
