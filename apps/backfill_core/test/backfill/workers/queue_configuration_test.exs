# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.QueueConfigurationTest do
  use ExUnit.Case, async: true

  test "every application worker has a consumer in production configuration" do
    config_path = Path.expand("../../../../../config/config.exs", __DIR__)
    config = Config.Reader.read!(config_path, env: :prod, target: :host)
    queues = config[:backfill_core][Oban][:queues] |> Keyword.keys() |> Enum.map(&to_string/1)
    {:ok, modules} = :application.get_key(:backfill_core, :modules)

    workers =
      Enum.filter(modules, fn module ->
        Code.ensure_loaded?(module) and function_exported?(module, :__opts__, 0) and
          Oban.Worker in List.flatten(module.module_info(:attributes)[:behaviour] || [])
      end)

    assert Backfill.Workers.PolicyFailureRetryWorker in workers

    for worker <- workers do
      queue = worker.new(%{}) |> Ecto.Changeset.get_field(:queue)

      assert queue in queues,
             "#{inspect(worker)} enqueues into unconfigured queue #{inspect(queue)}"
    end
  end
end
