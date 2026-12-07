# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Assistant.RuntimeTest do
  use Backfill.DataCase, async: false
  alias Backfill.{AccountsFixtures, Actor, Assistant, Tenants, TenantsFixtures}
  alias Backfill.Assistant.Runtime
  alias Backfill.Domains.Assistant, as: Store

  setup do
    tenant = TenantsFixtures.tenant_fixture(%{})
    {user, tenant, membership} = AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant})
    actor = Actor.new(user, tenant, membership)
    {:ok, tenant} = Tenants.update_tenant(tenant, %{assistant_enabled: true}, actor: actor)
    actor = %{actor | tenant: tenant}

    conversation =
      Store.create_conversation!(%{tenant_id: tenant.id, title: "Stream"}, Assistant.opts(actor))

    Phoenix.PubSub.subscribe(Backfill.PubSub, Runtime.topic(actor, conversation.id))
    previous = Application.get_env(:backfill, Backfill.AnthropicClient)
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listener)

    Application.put_env(:backfill, Backfill.AnthropicClient,
      api_key: "test-only",
      req_options: [url: "http://127.0.0.1:#{port}/messages"]
    )

    owner = self()

    server =
      spawn_link(fn ->
        {:ok, socket} = :gen_tcp.accept(listener)
        {:ok, request} = :gen_tcp.recv(socket, 0, 5_000)
        send(owner, {:provider_request, request})

        :ok =
          :gen_tcp.send(
            socket,
            "HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\ntransfer-encoding: chunked\r\n\r\n"
          )

        serve(socket)
      end)

    on_exit(fn ->
      Process.unlink(server)
      Process.exit(server, :kill)
      :gen_tcp.close(listener)

      if previous,
        do: Application.put_env(:backfill, Backfill.AnthropicClient, previous),
        else: Application.delete_env(:backfill, Backfill.AnthropicClient)
    end)

    %{actor: actor, conversation: conversation, server: server}
  end

  test "provider text reaches subscribers twice before completion and persists", ctx do
    assert {:ok, pid} =
             Runtime.start(ctx.actor, ctx.conversation.id, "Help me draft an entry", nil, [])

    monitor = Process.monitor(pid)
    assert_receive {:provider_request, request}, 5_000
    assert request =~ "POST /messages"

    send(
      ctx.server,
      {:event, %{type: "content_block_start", index: 0, content_block: %{type: "text", text: ""}}}
    )

    send(
      ctx.server,
      {:event,
       %{type: "content_block_delta", index: 0, delta: %{type: "text_delta", text: "First"}}}
    )

    assert_receive {:assistant_message, %{role: :assistant, text: "First", status: :running}},
                   5_000

    send(
      ctx.server,
      {:event,
       %{type: "content_block_delta", index: 0, delta: %{type: "text_delta", text: " second"}}}
    )

    assert_receive {:assistant_message,
                    %{role: :assistant, text: "First second", status: :running}},
                   5_000

    assert Runtime.active?(ctx.conversation.id)
    send(ctx.server, {:event, %{type: "content_block_stop", index: 0}})
    send(ctx.server, {:event, %{type: "message_delta", delta: %{stop_reason: "end_turn"}}})
    send(ctx.server, {:event, %{type: "message_stop"}})
    send(ctx.server, :finish)
    assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}, 5_000
    assert {:ok, messages} = Assistant.messages(ctx.actor, ctx.conversation.id)
    assert List.last(messages).text == "First second"
    assert List.last(messages).status == :complete
  end

  test "stop cancels an upstream request that has not completed", ctx do
    assert {:ok, pid} = Runtime.start(ctx.actor, ctx.conversation.id, "Help", nil, [])
    monitor = Process.monitor(pid)
    assert_receive {:provider_request, _}, 5_000
    Runtime.stop(ctx.actor, ctx.conversation.id)
    assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}, 5_000
    assert {:ok, messages} = Assistant.messages(ctx.actor, ctx.conversation.id)
    assert List.last(messages).status == :interrupted
    refute Runtime.active?(ctx.conversation.id)
  end

  defp serve(socket) do
    receive do
      {:event, event} ->
        bytes = "data: " <> Jason.encode!(event) <> "\n\n"

        :ok =
          :gen_tcp.send(socket, [Integer.to_string(byte_size(bytes), 16), "\r\n", bytes, "\r\n"])

        serve(socket)

      :finish ->
        :gen_tcp.send(socket, "0\r\n\r\n")
        :gen_tcp.close(socket)
    after
      10_000 -> :gen_tcp.close(socket)
    end
  end
end
