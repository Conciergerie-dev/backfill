# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Assistant.RuntimePrivacyTest do
  use Backfill.DataCase, async: false

  alias Backfill.{AccountsFixtures, Actor, AnthropicClient, Assistant, Tenants, TenantsFixtures}
  alias Backfill.Assistant.Runtime
  alias Backfill.Domains.Assistant, as: Store
  alias Backfill.Domains.Platform

  setup {Req.Test, :verify_on_exit!}

  setup do
    Req.Test.set_req_test_to_shared()
    tenant = TenantsFixtures.tenant_fixture(%{})
    {user, tenant, membership} = AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant})
    actor = Actor.new(user, tenant, membership)
    {:ok, tenant} = Tenants.update_tenant(tenant, %{assistant_enabled: true}, actor: actor)
    actor = %{actor | tenant: tenant}

    conversation =
      Store.create_conversation!(
        %{tenant_id: tenant.id, title: "Private turn"},
        Assistant.opts(actor)
      )

    previous = Application.get_env(:backfill, AnthropicClient)

    Application.put_env(:backfill, AnthropicClient,
      api_key: "synthetic-key",
      req_options: [plug: {Req.Test, __MODULE__}]
    )

    on_exit(fn ->
      if previous,
        do: Application.put_env(:backfill, AnthropicClient, previous),
        else: Application.delete_env(:backfill, AnthropicClient)
    end)

    owner = self()

    Req.Test.stub(__MODULE__, fn conn ->
      send(owner, :followup_request)

      conn
      |> Plug.Conn.put_resp_content_type("text/event-stream")
      |> Plug.Conn.send_resp(
        200,
        sse([
          %{type: "message_delta", delta: %{stop_reason: "end_turn"}},
          %{type: "message_stop"}
        ])
      )
    end)

    Req.Test.expect(__MODULE__, fn conn ->
      send(owner, {:provider_waiting, self()})

      receive do
        :continue -> :ok
      after
        5_000 -> flunk("Paused provider was not released or cancelled")
      end

      conn
      |> Plug.Conn.put_resp_content_type("text/event-stream")
      |> Plug.Conn.send_resp(
        200,
        sse([
          %{
            type: "content_block_start",
            index: 0,
            content_block: %{
              type: "tool_use",
              id: "tool_private",
              name: "find_customers",
              input: %{query: "Synthetic"}
            }
          },
          %{type: "content_block_stop", index: 0},
          %{type: "message_delta", delta: %{stop_reason: "tool_use"}},
          %{type: "message_stop"}
        ])
      )
    end)

    {:ok, pid} =
      Runtime.start(actor, conversation.id, "Synthetic confidential payment 123.45", nil, [])

    monitor = Process.monitor(pid)
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid, :normal) end)
    assert_receive {:provider_waiting, request_pid}, 5_000

    %{
      actor: actor,
      conversation: conversation,
      pid: pid,
      monitor: monitor,
      request_pid: request_pid
    }
  end

  test "administrator disable cancels an active upstream call", ctx do
    request_monitor = Process.monitor(ctx.request_pid)

    assert {:ok, %{assistant_enabled: false}} =
             Tenants.update_tenant(ctx.actor.tenant, %{assistant_enabled: false},
               actor: ctx.actor
             )

    assert_receive {:DOWN, ref, :process, pid, :normal}, 5_000
    assert ref == ctx.monitor and pid == ctx.pid
    assert_receive {:DOWN, ^request_monitor, :process, request_pid, _}, 5_000
    assert request_pid == ctx.request_pid
    refute_receive :followup_request
    assert {:ok, messages} = Assistant.messages(ctx.actor, ctx.conversation.id)
    assert List.last(messages).status == :interrupted

    assert {:error, :assistant_disabled} =
             Runtime.start(ctx.actor, ctx.conversation.id, "Follow up", nil, [])
  end

  test "every new call rechecks persisted enablement even without a disable notification", ctx do
    assert {:ok, %{assistant_enabled: false}} =
             Platform.update_tenant_admin_settings(ctx.actor.tenant, %{assistant_enabled: false},
               actor: ctx.actor,
               tenant: ctx.actor.tenant.id
             )

    assert {:error, :assistant_disabled} = Assistant.enabled_actor(ctx.actor)
    send(ctx.request_pid, :continue)
    assert_receive {:DOWN, ref, :process, pid, :normal}, 5_000
    assert ref == ctx.monitor and pid == ctx.pid
    refute_receive :followup_request
    assert {:ok, messages} = Assistant.messages(ctx.actor, ctx.conversation.id)
    assert List.last(messages).status == :interrupted
  end

  test "an enabled turn can still send an authorized follow-up", ctx do
    send(ctx.request_pid, :continue)
    assert_receive :followup_request, 5_000
    assert_receive {:DOWN, ref, :process, pid, :normal}, 5_000
    assert ref == ctx.monitor and pid == ctx.pid
    assert {:ok, messages} = Assistant.messages(ctx.actor, ctx.conversation.id)
    assert List.last(messages).status == :complete
  end

  defp sse(events), do: Enum.map_join(events, &("data: " <> Jason.encode!(&1) <> "\n\n"))
end
