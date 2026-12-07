# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.LedgerIncident do
  @moduledoc """
  Tracks connector containment and reconstruction scope for a tenant's Incident Rewind request.

  The selected mutation-group identity, requester, reason, connector lineage,
  and executable snapshots are immutable. An incident can bind one authenticated
  reconstruction scope after connector containment. The lifecycle ends at
  `scope_ready` or `failed`. Neither transition repairs data or resumes the connector.
  """

  use Ash.Resource,
    domain: Backfill.Domains.LedgerCI,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshStateMachine]

  use Backfill.ResourceRls

  use Backfill.ResourcePolicy,
    read: "finance:read",
    write: "connectors:write",
    write_actions: [:create]

  import Ecto.Query

  alias Ash.Changeset
  alias Backfill.Domains.LedgerCI
  alias Backfill.Repo

  alias Backfill.Resources.{
    CanonicalMutation,
    ConnectorConnection,
    ConnectorExtension,
    ExtensionVersion,
    LedgerMutationGroup,
    TenantConnection
  }

  @active_states [:requested, :containing, :contained, :scope_resolving]
  @lifecycle_actions [:contain, :contained, :resolve_scope, :scope_ready, :fail]
  @digest_regex ~r/\A[0-9a-f]{64}\z/

  postgres do
    table("ledger_incidents")
    repo(Backfill.Repo)

    references do
      reference(:tenant, on_delete: :delete)
      reference(:selected_mutation_group, ignore?: true)
      reference(:connector_connection, ignore?: true)
      reference(:canonical_connection, ignore?: true)
    end
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id, writable?: true)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:request_id, :uuid, allow_nil?: false)
    attribute(:selected_mutation_group_id, :uuid, allow_nil?: false)
    attribute(:selected_mutation_group_origin_digest, :string, allow_nil?: false)
    attribute(:connector_connection_id, :uuid, allow_nil?: false, writable?: false)
    attribute(:canonical_connection_id, :uuid, allow_nil?: false, writable?: false)

    attribute(:selected_extension_id, :uuid, allow_nil?: false, writable?: false)
    attribute(:selected_extension_version_id, :uuid, allow_nil?: false, writable?: false)
    attribute(:selected_executor_version, :string, allow_nil?: false, writable?: false)
    attribute(:selected_executor_digest, :string, allow_nil?: false, writable?: false)

    attribute(:current_connector_extension_id, :uuid, allow_nil?: false, writable?: false)
    attribute(:current_extension_version_id, :uuid, allow_nil?: false, writable?: false)
    attribute(:current_executor_version, :string, allow_nil?: false, writable?: false)
    attribute(:current_executor_digest, :string, allow_nil?: false, writable?: false)

    attribute(:requester_kind, :atom,
      allow_nil?: false,
      constraints: [one_of: [:actor, :system]]
    )

    attribute(:requester_actor_id, :uuid)
    attribute(:reason, :string, allow_nil?: false, constraints: [min_length: 1, max_length: 2000])

    attribute(:ticket_reference, :string,
      allow_nil?: false,
      constraints: [min_length: 1, max_length: 255]
    )

    attribute(:connector_fencing_token, :integer, constraints: [min: 1], writable?: false)
    attribute(:scope_digest, :string, writable?: false)
    attribute(:failure_code, :string, writable?: false)
    attribute(:failure_details, :map, writable?: false)
    attribute(:transition_sequence, :integer, allow_nil?: false, default: 1, writable?: false)
    attribute(:requested_at, :utc_datetime_usec, allow_nil?: false)
    attribute(:transitioned_at, :utc_datetime_usec, allow_nil?: false, writable?: false)
    attribute(:contained_at, :utc_datetime_usec, writable?: false)
    attribute(:scope_ready_at, :utc_datetime_usec, writable?: false)
    create_timestamp(:inserted_at, type: :utc_datetime_usec)
    update_timestamp(:updated_at, type: :utc_datetime_usec)
  end

  identities do
    identity(:tenant_request, [:tenant_id, :request_id])
    identity(:tenant_selected_group, [:tenant_id, :selected_mutation_group_id])
    identity(:tenant_incident_id, [:tenant_id, :id])
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )

    belongs_to(:selected_mutation_group, LedgerMutationGroup,
      attribute_type: :uuid,
      source_attribute: :selected_mutation_group_id,
      define_attribute?: false
    )

    belongs_to(:connector_connection, ConnectorConnection,
      attribute_type: :uuid,
      source_attribute: :connector_connection_id,
      define_attribute?: false
    )

    belongs_to(:canonical_connection, TenantConnection,
      attribute_type: :uuid,
      source_attribute: :canonical_connection_id,
      define_attribute?: false
    )

    has_many(:transitions, Backfill.Resources.LedgerIncidentTransition,
      destination_attribute: :ledger_incident_id,
      sort: [sequence: :asc]
    )
  end

  state_machine do
    initial_states([:requested])
    default_initial_state(:requested)
    state_attribute(:state)

    transitions do
      transition(:contain, from: :requested, to: :containing)
      transition(:contained, from: :containing, to: :contained)
      transition(:resolve_scope, from: :contained, to: :scope_resolving)
      transition(:scope_ready, from: :scope_resolving, to: :scope_ready)
      transition(:fail, from: @active_states, to: :failed)
    end
  end

  actions do
    defaults([:read])

    create :create do
      primary?(true)

      accept([
        :id,
        :tenant_id,
        :request_id,
        :selected_mutation_group_id,
        :selected_mutation_group_origin_digest,
        :requester_kind,
        :requester_actor_id,
        :reason,
        :ticket_reference,
        :requested_at
      ])

      argument(:request_event_id, :uuid, allow_nil?: false)
      validate(match(:selected_mutation_group_origin_digest, @digest_regex))
      validate(&validate_requester/2)

      change(fn changeset, _context ->
        requested_at = Changeset.get_attribute(changeset, :requested_at)

        changeset
        |> Changeset.force_change_attribute(:transition_sequence, 1)
        |> Changeset.force_change_attribute(:transitioned_at, requested_at)
        |> Changeset.before_action(&bind_authoritative_selection/1)
        |> Changeset.after_action(&persist_requested_transition/2)
      end)
    end

    update :contain do
      require_atomic?(false)
      accept([])
      argument(:expected_sequence, :integer, allow_nil?: false, constraints: [min: 1])
      argument(:transition_event_id, :uuid, allow_nil?: false)
      argument(:occurred_at, :utc_datetime_usec, allow_nil?: false)
      argument(:expected_fencing_token, :integer, allow_nil?: false, constraints: [min: 1])
      change(transition_state(:containing))

      change(fn changeset, _context ->
        Changeset.before_action(changeset, &prepare_transition(&1, :containing))
      end)
    end

    update :contained do
      require_atomic?(false)
      accept([])
      argument(:expected_sequence, :integer, allow_nil?: false, constraints: [min: 1])
      argument(:transition_event_id, :uuid, allow_nil?: false)
      argument(:occurred_at, :utc_datetime_usec, allow_nil?: false)
      argument(:expected_fencing_token, :integer, allow_nil?: false, constraints: [min: 1])
      change(transition_state(:contained))

      change(fn changeset, _context ->
        Changeset.before_action(changeset, &prepare_transition(&1, :contained))
      end)
    end

    update :resolve_scope do
      require_atomic?(false)
      accept([])
      argument(:expected_sequence, :integer, allow_nil?: false, constraints: [min: 1])
      argument(:transition_event_id, :uuid, allow_nil?: false)
      argument(:occurred_at, :utc_datetime_usec, allow_nil?: false)
      argument(:expected_fencing_token, :integer, allow_nil?: false, constraints: [min: 1])
      change(transition_state(:scope_resolving))

      change(fn changeset, _context ->
        Changeset.before_action(changeset, &prepare_transition(&1, :scope_resolving))
      end)
    end

    update :scope_ready do
      require_atomic?(false)
      accept([])
      argument(:expected_sequence, :integer, allow_nil?: false, constraints: [min: 1])
      argument(:transition_event_id, :uuid, allow_nil?: false)
      argument(:occurred_at, :utc_datetime_usec, allow_nil?: false)
      argument(:expected_fencing_token, :integer, allow_nil?: false, constraints: [min: 1])
      argument(:scope_digest, :string, allow_nil?: false, constraints: [match: @digest_regex])
      change(transition_state(:scope_ready))

      change(fn changeset, _context ->
        Changeset.before_action(changeset, &prepare_transition(&1, :scope_ready))
      end)
    end

    update :fail do
      require_atomic?(false)
      accept([])
      argument(:expected_sequence, :integer, allow_nil?: false, constraints: [min: 1])
      argument(:transition_event_id, :uuid, allow_nil?: false)
      argument(:occurred_at, :utc_datetime_usec, allow_nil?: false)
      argument(:failure_code, :string, allow_nil?: false)
      argument(:failure_details, :map, allow_nil?: false, default: %{})
      change(transition_state(:failed))

      change(fn changeset, _context ->
        Changeset.before_action(changeset, &prepare_transition(&1, :failed))
      end)
    end
  end

  policies do
    policy action(@lifecycle_actions) do
      authorize_if(actor_attribute_equals(:is_system_admin, true))
    end
  end

  defp bind_authoritative_selection(changeset) do
    tenant_id = Changeset.get_attribute(changeset, :tenant_id)
    group_id = Changeset.get_attribute(changeset, :selected_mutation_group_id)
    supplied_digest = Changeset.get_attribute(changeset, :selected_mutation_group_origin_digest)

    Repo.put_tenant(to_string(tenant_id))

    selection =
      from(group in LedgerMutationGroup,
        join: connection in ConnectorConnection,
        on:
          connection.id == group.connector_connection_id and
            connection.tenant_id == group.tenant_id,
        join: connector_extension in ConnectorExtension,
        on:
          connector_extension.id == connection.connector_extension_id and
            connector_extension.tenant_id == connection.tenant_id,
        join: extension_version in ExtensionVersion,
        on:
          extension_version.id == connector_extension.extension_version_id and
            extension_version.tenant_id == connector_extension.tenant_id,
        where: group.id == ^group_id and group.tenant_id == ^tenant_id,
        select: {group, connection, connector_extension, extension_version}
      )
      |> Repo.one()

    with {group, connection, connector_extension, extension_version} <- selection,
         :ok <- validate_selected_group(group, supplied_digest),
         true <- canonical_connection_exists?(tenant_id, group.canonical_connection_id),
         true <- effective_mutation_exists?(tenant_id, group.id) do
      changeset
      |> Changeset.force_change_attribute(:connector_connection_id, connection.id)
      |> Changeset.force_change_attribute(:canonical_connection_id, group.canonical_connection_id)
      |> Changeset.force_change_attribute(:selected_extension_id, group.extension_id)
      |> Changeset.force_change_attribute(
        :selected_extension_version_id,
        group.extension_version_id
      )
      |> Changeset.force_change_attribute(:selected_executor_version, group.executor_version)
      |> Changeset.force_change_attribute(:selected_executor_digest, group.executor_digest)
      |> Changeset.force_change_attribute(:current_connector_extension_id, connector_extension.id)
      |> Changeset.force_change_attribute(
        :current_extension_version_id,
        connector_extension.extension_version_id
      )
      |> Changeset.force_change_attribute(:current_executor_version, connector_extension.version)
      |> Changeset.force_change_attribute(
        :current_executor_digest,
        extension_version.content_digest
      )
    else
      nil ->
        Changeset.add_error(changeset,
          field: :selected_mutation_group_id,
          message: "is not visible with its runtime connector in this tenant"
        )

      false ->
        Changeset.add_error(changeset,
          field: :selected_mutation_group_id,
          message: "has no committed effective mutation or canonical connection"
        )

      {:error, message} ->
        Changeset.add_error(changeset,
          field: :selected_mutation_group_id,
          message: message
        )
    end
  end

  defp validate_selected_group(group, supplied_digest) do
    [
      {group.status == :committed, "must be committed"},
      {group.group_kind == :connector, "must be a connector group"},
      {group.origin_digest == supplied_digest, "origin digest does not match"},
      {not is_nil(group.connector_connection_id), "runtime connection is missing"},
      {not is_nil(group.canonical_connection_id), "canonical connection is missing"},
      {not is_nil(group.extension_id), "selected extension identity is missing"},
      {not is_nil(group.extension_version_id), "selected extension version is missing"},
      {group.executor_digest not in [nil, ""], "selected executable digest is missing"}
    ]
    |> Enum.find_value(:ok, fn
      {true, _message} -> nil
      {false, message} -> {:error, message}
    end)
  end

  defp canonical_connection_exists?(tenant_id, connection_id) do
    not is_nil(connection_id) and
      Repo.exists?(
        from(connection in TenantConnection,
          where: connection.tenant_id == ^tenant_id and connection.id == ^connection_id
        )
      )
  end

  defp effective_mutation_exists?(tenant_id, group_id) do
    Repo.exists?(
      from(mutation in CanonicalMutation,
        where:
          mutation.tenant_id == ^tenant_id and mutation.mutation_group_id == ^group_id and
            mutation.outcome == :version_created
      )
    )
  end

  defp persist_requested_transition(changeset, incident) do
    event_id = Changeset.get_argument(changeset, :request_event_id)

    persist_transition(
      incident,
      nil,
      :requested,
      1,
      event_id,
      incident.requested_at,
      nil,
      %{}
    )
  end

  defp prepare_transition(changeset, to_state) do
    expected_sequence = Changeset.get_argument(changeset, :expected_sequence)
    occurred_at = Changeset.get_argument(changeset, :occurred_at)
    event_id = Changeset.get_argument(changeset, :transition_event_id)
    from_state = changeset.data.state

    changeset = validate_current_incident(changeset, from_state, expected_sequence, occurred_at)

    changeset =
      case to_state do
        :failed -> changeset
        _state -> validate_contained_connection(changeset, to_state)
      end

    token =
      case to_state do
        :failed -> changeset.data.connector_fencing_token
        _state -> Changeset.get_argument(changeset, :expected_fencing_token)
      end

    next_sequence = expected_sequence + 1

    changeset
    |> Changeset.force_change_attribute(:transition_sequence, next_sequence)
    |> Changeset.force_change_attribute(:transitioned_at, occurred_at)
    |> set_transition_fields(to_state, occurred_at, token)
    |> Changeset.after_action(fn _changeset, incident ->
      persist_transition(
        incident,
        from_state,
        to_state,
        next_sequence,
        event_id,
        occurred_at,
        token,
        transition_metadata(incident, to_state)
      )
    end)
  end

  defp validate_current_incident(changeset, expected_state, expected_sequence, occurred_at) do
    tenant_id = to_string(changeset.data.tenant_id)
    incident_id = to_string(changeset.data.id)
    Repo.put_tenant(tenant_id)
    Repo.advisory_xact_lock("ledger_incident_transition", incident_id)

    current =
      Repo.query!(
        "SELECT state, transition_sequence, transitioned_at FROM ledger_incidents WHERE id = $1::uuid",
        [Ecto.UUID.dump!(incident_id)]
      ).rows
      |> case do
        [[state, sequence, transitioned_at]] -> {state, sequence, transitioned_at}
        [] -> nil
      end

    cond do
      is_nil(current) ->
        Changeset.add_error(changeset,
          field: :id,
          message: "incident is not visible in the active tenant context"
        )

      elem(current, 0) != Atom.to_string(expected_state) or elem(current, 1) != expected_sequence ->
        Changeset.add_error(changeset,
          field: :expected_sequence,
          message: "does not match current incident state and sequence"
        )

      transition_precedes?(occurred_at, elem(current, 2)) ->
        Changeset.add_error(changeset,
          field: :occurred_at,
          message: "must not precede the previous incident transition"
        )

      true ->
        changeset
    end
  end

  defp transition_precedes?(%DateTime{} = occurred_at, %NaiveDateTime{} = previous) do
    occurred_at
    |> DateTime.to_naive()
    |> NaiveDateTime.compare(previous)
    |> Kernel.==(:lt)
  end

  defp transition_precedes?(%DateTime{} = occurred_at, %DateTime{} = previous) do
    DateTime.compare(occurred_at, previous) == :lt
  end

  defp validate_contained_connection(changeset, to_state) do
    expected_token = Changeset.get_argument(changeset, :expected_fencing_token)

    required_states =
      if(to_state == :containing, do: ~w(fencing draining contained), else: ~w(contained))

    current =
      Repo.query!(
        """
        SELECT containment_state, fencing_token, active_ledger_incident_id
        FROM connector_connections
        WHERE id = $1::uuid
        """,
        [Ecto.UUID.dump!(to_string(changeset.data.connector_connection_id))]
      ).rows
      |> case do
        [[state, token, incident_id]] -> {state, token, Ecto.UUID.load!(incident_id)}
        [] -> nil
      end

    if current && elem(current, 0) in required_states && elem(current, 1) == expected_token &&
         elem(current, 2) == changeset.data.id do
      changeset
    else
      Changeset.add_error(changeset,
        field: :expected_fencing_token,
        message: "does not authenticate the incident's required connector containment state"
      )
    end
  end

  defp set_transition_fields(changeset, :containing, _occurred_at, token),
    do: Changeset.force_change_attribute(changeset, :connector_fencing_token, token)

  defp set_transition_fields(changeset, :contained, occurred_at, _token),
    do: Changeset.force_change_attribute(changeset, :contained_at, occurred_at)

  defp set_transition_fields(changeset, :scope_ready, occurred_at, _token) do
    changeset
    |> Changeset.force_change_attribute(
      :scope_digest,
      Changeset.get_argument(changeset, :scope_digest)
    )
    |> Changeset.force_change_attribute(:scope_ready_at, occurred_at)
  end

  defp set_transition_fields(changeset, :failed, _occurred_at, _token) do
    changeset
    |> Changeset.force_change_attribute(
      :failure_code,
      Changeset.get_argument(changeset, :failure_code)
    )
    |> Changeset.force_change_attribute(
      :failure_details,
      Changeset.get_argument(changeset, :failure_details)
    )
  end

  defp set_transition_fields(changeset, _state, _occurred_at, _token), do: changeset

  defp transition_metadata(incident, :scope_ready), do: %{"scope_digest" => incident.scope_digest}

  defp transition_metadata(incident, :failed) do
    %{"failure_code" => incident.failure_code, "failure_details" => incident.failure_details}
  end

  defp transition_metadata(_incident, _state), do: %{}

  defp persist_transition(
         incident,
         from_state,
         to_state,
         sequence,
         event_id,
         occurred_at,
         token,
         metadata
       ) do
    LedgerCI.create_incident_transition(
      %{
        tenant_id: incident.tenant_id,
        ledger_incident_id: incident.id,
        sequence: sequence,
        event_id: event_id,
        from_state: from_state,
        to_state: to_state,
        connector_fencing_token: token,
        occurred_at: occurred_at,
        metadata: metadata
      },
      tenant: incident.tenant_id,
      authorize?: false
    )
    |> case do
      {:ok, _transition} -> {:ok, incident}
      {:error, error} -> {:error, error}
    end
  end

  defp validate_requester(changeset, _context) do
    case {
      Changeset.get_attribute(changeset, :requester_kind),
      Changeset.get_attribute(changeset, :requester_actor_id)
    } do
      {:actor, actor_id} when not is_nil(actor_id) ->
        :ok

      {:system, nil} ->
        :ok

      {:actor, nil} ->
        {:error, field: :requester_actor_id, message: "is required for actor requests"}

      {:system, _actor_id} ->
        {:error, field: :requester_actor_id, message: "must be empty for system requests"}

      _other ->
        :ok
    end
  end
end
