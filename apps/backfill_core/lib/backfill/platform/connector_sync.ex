# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.ConnectorSync do
  @moduledoc "Durable native connector checkpoints with immutable partition identities."

  require Ash.Query
  alias Backfill.Platform.ConnectorSyncResumePolicy
  alias Backfill.Resources.TenantSyncCursor

  @schema_version 1

  def get_checkpoint(connector_runtime, stream, opts \\ %{}) do
    with {:ok, context} <- checkpoint_context(connector_runtime, stream, opts),
         {:ok, cursor} <- read_cursor(context),
         :ok <- validate_native_cursor(connector_runtime, cursor, context) do
      {:ok, checkpoint_value(cursor, context)}
    end
  end

  def set_checkpoint(connector_runtime, stream, checkpoint, opts \\ %{}) do
    with {:ok, context} <- checkpoint_context(connector_runtime, stream, opts) do
      now = DateTime.utc_now()
      cursor_value = cursor_value(checkpoint)

      case read_cursor(context) do
        {:ok, nil} ->
          state = checkpoint_state(connector_runtime, context, checkpoint, nil, now)
          create_cursor(context, checkpoint, cursor_value, state, now)

        {:ok, cursor} ->
          state = checkpoint_state(connector_runtime, context, checkpoint, cursor, now)
          update_cursor(cursor, context, checkpoint, cursor_value, state, now)

        {:error, error} ->
          {:error, "sync.setCheckpoint failed to read existing checkpoint: #{inspect(error)}"}
      end
    end
  end

  defp checkpoint_context(connector_runtime, stream, opts) do
    with {:ok, context} <- stream_context(connector_runtime, stream),
         {:ok, partition} <- checkpoint_partition(opts) do
      {:ok, Map.merge(context, partition)}
    end
  end

  defp stream_context(nil, _stream) do
    {:error, "sync.* requires connector connection context."}
  end

  defp stream_context(%{native_connection: connection, descriptor: descriptor}, stream) do
    case Enum.find(descriptor.streams, &(&1.key == stream)) do
      nil ->
        {:error, "Unknown native connector stream"}

      definition ->
        {:ok,
         %{
           tenant_id: connection.tenant_id,
           connector: connection.connector,
           connection_id: connection.connection_id,
           stream: stream,
           native_provider: descriptor.provider,
           native_cursor_version: definition.cursor_version,
           stream_mode: to_string(definition.mode)
         }}
    end
  end

  defp checkpoint_partition(opts) when is_map(opts) do
    case Map.get(opts, "partition") || Map.get(opts, :partition) do
      nil ->
        {:ok, %{partition: nil, partition_hash: nil}}

      partition when is_map(partition) ->
        canonical = canonical_partition(partition)
        encoded = Jason.encode!(canonical)
        hash = :crypto.hash(:sha256, encoded) |> Base.encode16(case: :lower)

        {:ok, %{partition: canonical, partition_hash: hash}}

      _partition ->
        {:error, "sync checkpoint partition must be an object."}
    end
  end

  defp checkpoint_partition(_opts), do: {:ok, %{partition: nil, partition_hash: nil}}

  defp canonical_partition(partition) when is_map(partition) do
    partition
    |> Enum.map(fn {key, value} -> {to_string(key), canonical_partition_value(value)} end)
    |> Enum.sort_by(fn {key, _value} -> key end)
    |> Map.new()
  end

  defp canonical_partition_value(value) when is_map(value), do: canonical_partition(value)

  defp canonical_partition_value(value) when is_list(value) do
    Enum.map(value, &canonical_partition_value/1)
  end

  defp canonical_partition_value(value), do: value

  defp read_cursor(context) do
    TenantSyncCursor
    |> Ash.Query.for_read(:for_stream, %{
      connector: context.connector,
      connection_id: context.connection_id,
      stream: context.stream
    })
    |> Ash.read_one(tenant: context.tenant_id, authorize?: false)
  end

  defp create_cursor(context, checkpoint, cursor_value, state, now) do
    TenantSyncCursor
    |> Ash.Changeset.for_create(:create, %{
      connector: context.connector,
      connection_id: context.connection_id,
      stream: context.stream,
      cursor_value: cursor_value,
      state: state
    })
    |> Ash.Changeset.force_change_attribute(:last_synced_at, now)
    |> Ash.create(tenant: context.tenant_id, authorize?: false)
    |> case do
      {:ok, _cursor} -> {:ok, checkpoint}
      {:error, error} -> {:error, "sync.setCheckpoint failed: #{inspect(error)}"}
    end
  end

  defp update_cursor(cursor, context, checkpoint, cursor_value, state, now) do
    cursor
    |> Ash.Changeset.for_update(:update, %{
      cursor_value: cursor_value,
      state: state,
      last_synced_at: now
    })
    |> Ash.update(tenant: context.tenant_id, authorize?: false)
    |> case do
      {:ok, _cursor} -> {:ok, checkpoint}
      {:error, error} -> {:error, "sync.setCheckpoint failed: #{inspect(error)}"}
    end
  end

  defp checkpoint_state(
         connector_runtime,
         %{partition_hash: nil} = context,
         checkpoint,
         previous_cursor,
         now
       ) do
    %{
      "schemaVersion" => @schema_version,
      "checkpoint" => checkpoint,
      "resume" =>
        ConnectorSyncResumePolicy.checkpoint_metadata(
          checkpoint_value(previous_cursor),
          previous_cursor_value(previous_cursor),
          cursor_updated_at(previous_cursor),
          now
        ),
      "updatedAt" => DateTime.to_iso8601(now)
    }
    |> Map.merge(checkpoint_identity(connector_runtime, context))
  end

  defp checkpoint_state(
         connector_runtime,
         %{partition_hash: partition_hash, partition: partition} = context,
         checkpoint,
         previous_cursor,
         now
       ) do
    previous_state = if previous_cursor, do: previous_cursor.state || %{}, else: %{}
    previous_partition = previous_partition_state(previous_cursor, partition_hash)

    partition_state = %{
      "schemaVersion" => @schema_version,
      "partition" => partition,
      "partitionHash" => partition_hash,
      "checkpoint" => checkpoint,
      "cursorValue" => cursor_value(checkpoint),
      "resume" =>
        ConnectorSyncResumePolicy.checkpoint_metadata(
          partition_checkpoint(previous_partition),
          partition_cursor_value(previous_partition),
          partition_updated_at(previous_partition),
          now
        ),
      "updatedAt" => DateTime.to_iso8601(now)
    }

    previous_state
    |> Map.put("schemaVersion", @schema_version)
    |> Map.merge(checkpoint_identity(connector_runtime, context))
    |> Map.put("updatedAt", DateTime.to_iso8601(now))
    |> Map.put(
      "partitions",
      previous_state |> partition_map() |> Map.put(partition_hash, partition_state)
    )
  end

  defp validate_native_cursor(%{native_connection: connection}, cursor, context)
       when not is_nil(cursor) do
    if cursor.state["canonicalConnectionId"] == connection.id and
         cursor.state["nativeProvider"] == context.native_provider and
         cursor.state["nativeCursorVersion"] == context.native_cursor_version,
       do: :ok,
       else: {:error, "Native checkpoint identity or cursor version requires explicit migration"}
  end

  defp validate_native_cursor(_runtime, _cursor, _context), do: :ok

  defp checkpoint_identity(%{native_connection: connection, identity: identity}, context) do
    %{
      "canonicalConnectionId" => connection.id,
      "nativeImplementation" => identity,
      "nativeProvider" => context.native_provider,
      "nativeCursorVersion" => context.native_cursor_version
    }
  end

  defp checkpoint_value(nil, _context), do: nil

  defp checkpoint_value(cursor, %{partition_hash: partition_hash})
       when is_binary(partition_hash) do
    cursor
    |> previous_partition_state(partition_hash)
    |> partition_checkpoint()
  end

  defp checkpoint_value(cursor, _context), do: checkpoint_value(cursor)

  defp checkpoint_value(nil), do: nil

  defp checkpoint_value(%{state: %{"checkpoint" => checkpoint}}), do: checkpoint

  defp checkpoint_value(%{state: %{"partitions" => partitions}}) when is_map(partitions), do: nil

  defp checkpoint_value(%{cursor_value: nil, state: state}) when map_size(state) == 0, do: nil

  defp checkpoint_value(%{cursor_value: nil, state: state}), do: state

  defp checkpoint_value(%{cursor_value: cursor_value}), do: %{"cursorValue" => cursor_value}

  defp previous_partition_state(nil, _partition_hash), do: nil

  defp previous_partition_state(%{state: state}, partition_hash) when is_map(state) do
    state
    |> partition_map()
    |> Map.get(partition_hash)
  end

  defp previous_partition_state(_cursor, _partition_hash), do: nil

  defp partition_map(%{"partitions" => partitions}) when is_map(partitions), do: partitions

  defp partition_map(_state), do: %{}

  defp partition_checkpoint(%{"checkpoint" => checkpoint}), do: checkpoint

  defp partition_checkpoint(_partition), do: nil

  defp partition_cursor_value(%{"cursorValue" => cursor_value}), do: cursor_value

  defp partition_cursor_value(_partition), do: nil

  defp partition_updated_at(%{"updatedAt" => updated_at}) when is_binary(updated_at) do
    case DateTime.from_iso8601(updated_at) do
      {:ok, datetime, _offset} -> datetime
      _error -> nil
    end
  end

  defp partition_updated_at(_partition), do: nil

  defp cursor_value(checkpoint) when is_binary(checkpoint), do: checkpoint

  defp cursor_value(checkpoint) when is_map(checkpoint) do
    checkpoint["cursorValue"] ||
      checkpoint["cursor_value"] ||
      checkpoint["pageToken"] ||
      checkpoint["page_token"] ||
      checkpoint["nextCursor"] ||
      checkpoint["next_cursor"]
  end

  defp cursor_value(_checkpoint), do: nil

  defp previous_cursor_value(nil), do: nil

  defp previous_cursor_value(cursor), do: cursor.cursor_value

  defp cursor_updated_at(nil), do: nil

  defp cursor_updated_at(cursor), do: cursor.last_synced_at
end
