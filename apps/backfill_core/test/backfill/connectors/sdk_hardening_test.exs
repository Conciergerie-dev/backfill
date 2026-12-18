# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.SDKHardeningTest do
  use ExUnit.Case, async: true

  alias Backfill.Connectors.ConfigHelper
  alias Backfill.Connectors.SDK.HTTP
  alias Backfill.Platform.HttpAllowlist

  defmodule SchemaConnector do
    use Backfill.Connectors.SDK

    connection do
      field(:environment, :select,
        options: [{"Sandbox", "sandbox"}, {"Production", "production"}]
      )

      field(:notes, :text, rows: 5)
      field(:api_token, :string, secret: true)
    end

    @impl true
    def validate_connection(_attrs), do: :ok

    @impl true
    def test_connection(_connection), do: {:ok, "ok"}

    @impl true
    def setup_instructions, do: nil

    @impl true
    def webhook_url_template, do: nil
  end

  test "SDK normalizes select options to %{label, value} maps" do
    env = Enum.find(SchemaConnector.connection_schema(), &(&1.key == :environment))

    assert [%{label: "Sandbox", value: "sandbox"}, %{label: "Production", value: "production"}] =
             env.options
  end

  test "SDK enforces rows only for :text fields" do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    name = Module.concat(__MODULE__, :"BadRows#{System.unique_integer([:positive])}")

    src = """
    defmodule #{name} do
      use Backfill.Connectors.SDK

      connection do
        field(:bad, :string, rows: 2)
      end

      def validate_connection(_), do: :ok
      def test_connection(_), do: {:ok, "ok"}
    end
    """

    assert_raise ArgumentError, ~r/rows:\s*.*only supported for :text/i, fn ->
      Code.compile_string(src)
    end
  end

  test "SDK enforces options only for :select/:multiselect fields" do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    name = Module.concat(__MODULE__, :"BadOptions#{System.unique_integer([:positive])}")

    src = """
    defmodule #{name} do
      use Backfill.Connectors.SDK

      connection do
        field(:bad, :string, options: [{"A", "a"}])
      end

      def validate_connection(_), do: :ok
      def test_connection(_), do: {:ok, "ok"}
    end
    """

    assert_raise ArgumentError, ~r/does not support `options:`/i, fn ->
      Code.compile_string(src)
    end
  end

  test "secret fields are treated as secrets by ConfigHelper.split_config_and_secrets/2" do
    schema = SchemaConnector.connection_schema()

    {config, secrets} =
      ConfigHelper.split_config_and_secrets(%{"api_token" => "secret", "notes" => "hi"}, schema)

    assert config == %{"notes" => "hi"}
    assert secrets == %{"api_token" => "secret"}
  end

  test "HTTP.require_field/3 returns field-level errors" do
    assert {:error, %{api_key: "missing"}} = HTTP.require_field(%{}, :api_key, "missing")
    assert {:ok, %{api_key: "ok"}} = HTTP.require_field(%{api_key: "ok"}, :api_key, "missing")
  end

  test "HTTP.or_error/3 returns {:error, reason, message} for status matches" do
    resp = {:ok, %{status: 401}}
    assert {:error, :unauthorized, "nope"} = HTTP.or_error(resp, :unauthorized, "nope")
  end

  test "HTTP.get/3 blocks internal hosts before dispatch" do
    assert_raise RuntimeError, ~r/private\/internal IP/, fn ->
      HTTP.get(%{}, "https://localhost/admin",
        req: [
          request: fn _url, _opts ->
            flunk("request should not be dispatched")
          end
        ]
      )
    end
  end

  test "HTTP.get/3 uses SSRF preflight and DNS pinning" do
    original = Application.get_env(:backfill_core, HttpAllowlist, [])
    test_pid = self()

    Application.put_env(:backfill_core, HttpAllowlist,
      resolver_fun: fn "api.example.com" -> [{93, 184, 216, 34}] end
    )

    on_exit(fn -> Application.put_env(:backfill_core, HttpAllowlist, original) end)

    assert {:ok, %{status: 200}} =
             HTTP.get(%{}, "https://api.example.com/v1/ping",
               req: [
                 redirect: true,
                 request: fn url, opts ->
                   send(test_pid, {:request, url, opts})
                   {:ok, %{status: 200}}
                 end
               ]
             )

    assert_receive {:request, "https://93.184.216.34/v1/ping", opts}
    assert Keyword.fetch!(opts, :connect_options) == [hostname: "api.example.com"]
    assert Keyword.fetch!(opts, :redirect) == false
  end
end
