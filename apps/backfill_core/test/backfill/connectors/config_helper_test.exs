# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.ConfigHelperTest do
  use ExUnit.Case, async: true

  alias Backfill.Connectors.ConfigHelper

  describe "split_config_and_secrets/2" do
    test "separates password fields into secrets" do
      schema = [
        %{key: :api_key, type: :password},
        %{key: :webhook_secret, type: :password},
        %{key: :shop_domain, type: :url},
        %{key: :test_mode, type: :boolean}
      ]

      attrs = %{
        "api_key" => "secret_key",
        "webhook_secret" => "whsec_123",
        "shop_domain" => "example.com",
        "test_mode" => "true"
      }

      {config, secrets} = ConfigHelper.split_config_and_secrets(attrs, schema)

      assert secrets["api_key"] == "secret_key"
      assert secrets["webhook_secret"] == "whsec_123"
      assert config["shop_domain"] == "example.com"
      assert config["test_mode"] == true
      refute Map.has_key?(config, "api_key")
      refute Map.has_key?(config, "webhook_secret")
    end

    test "coerces boolean string values to actual booleans" do
      schema = [
        %{key: :enabled, type: :boolean},
        %{key: :test_mode, type: :boolean}
      ]

      attrs = %{
        "enabled" => "true",
        "test_mode" => "false"
      }

      {config, _secrets} = ConfigHelper.split_config_and_secrets(attrs, schema)

      assert config["enabled"] == true
      assert config["test_mode"] == false
    end

    test "coerces number string values to actual numbers" do
      schema = [
        %{key: :timeout, type: :number},
        %{key: :rate_limit, type: :integer}
      ]

      attrs = %{
        "timeout" => "30.5",
        "rate_limit" => "100"
      }

      {config, _secrets} = ConfigHelper.split_config_and_secrets(attrs, schema)

      assert config["timeout"] == 30.5
      assert config["rate_limit"] == 100
    end

    test "handles empty strings for number fields" do
      schema = [
        %{key: :expiry_days, type: :number}
      ]

      attrs = %{
        "expiry_days" => ""
      }

      {config, _secrets} = ConfigHelper.split_config_and_secrets(attrs, schema)

      assert config["expiry_days"] == nil
    end

    test "preserves actual boolean values" do
      schema = [
        %{key: :enabled, type: :boolean}
      ]

      attrs = %{
        "enabled" => true
      }

      {config, _secrets} = ConfigHelper.split_config_and_secrets(attrs, schema)

      assert config["enabled"] == true
    end

    test "handles fields marked with secret: true" do
      schema = [
        %{key: :client_secret, type: :string, secret: true},
        %{key: :client_id, type: :string}
      ]

      attrs = %{
        "client_secret" => "my_secret",
        "client_id" => "my_client"
      }

      {config, secrets} = ConfigHelper.split_config_and_secrets(attrs, schema)

      assert secrets["client_secret"] == "my_secret"
      assert config["client_id"] == "my_client"
      refute Map.has_key?(config, "client_secret")
    end

    test "works with atom keys in attrs" do
      schema = [
        %{key: :enabled, type: :boolean},
        %{key: :name, type: :string}
      ]

      attrs = %{
        enabled: "true",
        name: "Test"
      }

      {config, _secrets} = ConfigHelper.split_config_and_secrets(attrs, schema)

      assert config[:enabled] == true
      assert config[:name] == "Test"
    end
  end
end
