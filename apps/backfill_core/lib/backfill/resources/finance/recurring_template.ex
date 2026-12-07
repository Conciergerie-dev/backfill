# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.RecurringTemplate do
  @moduledoc """
  Stores a recurring invoice or vendor bill template.

  The template itself is not GL-posting. Workers instantiate the stored payload
  through the existing document workflows so generated documents still get
  canonical versions and journal policy dispatch.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Finance,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Backfill.Notifiers.AuditNotifier]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  alias Ash.Changeset
  alias Backfill.RecurringTemplates.Schedule
  alias Crontab.CronExpression.Parser, as: CronParser

  postgres do
    table("finance_recurring_templates")
    repo(Backfill.Repo)
    migration_types(max_occurrences: :integer, occurrence_count: :integer)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:name, :string, allow_nil?: false)

    attribute :entity_type, :atom do
      constraints(one_of: [:invoice, :vendor_bill])
      allow_nil?(false)
    end

    attribute :mode, :atom do
      constraints(one_of: [:scheduled, :reminder])
      default(:scheduled)
      allow_nil?(false)
    end

    attribute(:schedule, :string, allow_nil?: false)
    attribute(:payload, :map, default: %{}, allow_nil?: false)
    attribute(:next_run_at, :utc_datetime_usec)
    attribute(:last_run_at, :utc_datetime_usec)
    attribute(:start_date, :date)

    attribute :end_type, :atom do
      constraints(one_of: [:never, :on_date, :after_count])
      default(:never)
      allow_nil?(false)
    end

    attribute(:end_date, :date)
    attribute(:max_occurrences, :integer)
    attribute(:occurrence_count, :integer, default: 0, allow_nil?: false)
    attribute(:active, :boolean, default: true, allow_nil?: false)
    attribute(:metadata, :map, default: %{}, allow_nil?: false)

    timestamps(type: :utc_datetime_usec)
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )
  end

  actions do
    defaults([:read, :destroy])

    create :create do
      primary?(true)

      accept([
        :name,
        :entity_type,
        :mode,
        :schedule,
        :payload,
        :next_run_at,
        :start_date,
        :end_type,
        :end_date,
        :max_occurrences,
        :active,
        :metadata
      ])

      validate(&validate_schedule/2)

      change(fn changeset, _context ->
        maybe_set_initial_next_run(changeset)
      end)
    end

    update :update do
      primary?(true)
      require_atomic?(false)

      accept([
        :name,
        :entity_type,
        :mode,
        :schedule,
        :payload,
        :next_run_at,
        :start_date,
        :end_type,
        :end_date,
        :max_occurrences,
        :active,
        :metadata
      ])

      validate(&validate_schedule/2)

      change(fn changeset, _context ->
        maybe_set_initial_next_run(changeset)
      end)
    end

    update :record_run do
      require_atomic?(false)

      argument(:last_run_at, :utc_datetime_usec, allow_nil?: false)
      argument(:next_run_at, :utc_datetime_usec, allow_nil?: true)

      change(fn changeset, _context ->
        next_run_at = Changeset.get_argument(changeset, :next_run_at)
        last_run_at = Changeset.get_argument(changeset, :last_run_at)
        occurrence_count = Changeset.get_attribute(changeset, :occurrence_count) + 1

        active =
          still_active_after_run?(
            Changeset.get_attribute(changeset, :end_type),
            Changeset.get_attribute(changeset, :end_date),
            Changeset.get_attribute(changeset, :max_occurrences),
            occurrence_count,
            next_run_at
          )

        changeset
        |> Changeset.change_attribute(:last_run_at, last_run_at)
        |> Changeset.change_attribute(:occurrence_count, occurrence_count)
        |> Changeset.change_attribute(:next_run_at, if(active, do: next_run_at, else: nil))
        |> Changeset.change_attribute(:active, active)
      end)
    end

    update :pause do
      require_atomic?(false)
      accept([])

      change(fn changeset, _context ->
        Changeset.change_attribute(changeset, :active, false)
      end)
    end

    update :resume do
      require_atomic?(false)
      accept([])

      change(fn changeset, _context ->
        changeset
        |> Changeset.change_attribute(:active, true)
        |> maybe_set_initial_next_run()
      end)
    end

    read :due do
      argument(:as_of, :utc_datetime_usec,
        allow_nil?: false,
        default: &DateTime.utc_now/0
      )

      filter(expr(active == true and not is_nil(next_run_at) and next_run_at <= ^arg(:as_of)))
      prepare(build(sort: [next_run_at: :asc]))
    end
  end

  defp validate_schedule(changeset, _context) do
    schedule = Changeset.get_attribute(changeset, :schedule)

    case CronParser.parse(schedule) do
      {:ok, _cron} -> :ok
      _ -> {:error, field: :schedule, message: "must be a valid cron expression"}
    end
  end

  defp maybe_set_initial_next_run(changeset) do
    schedule = Changeset.get_attribute(changeset, :schedule)
    active = Changeset.get_attribute(changeset, :active)

    cond do
      not active ->
        changeset

      is_nil(schedule) ->
        changeset

      Changeset.get_attribute(changeset, :next_run_at) ->
        changeset

      true ->
        base =
          case Changeset.get_attribute(changeset, :start_date) do
            %Date{} = date -> DateTime.new!(date, ~T[00:00:00], "Etc/UTC")
            _ -> DateTime.utc_now()
          end

        case Schedule.next_run(schedule, DateTime.add(base, -1, :second)) do
          nil -> changeset
          next_run -> Changeset.change_attribute(changeset, :next_run_at, next_run)
        end
    end
  end

  defp still_active_after_run?(
         :after_count,
         _end_date,
         max_occurrences,
         occurrence_count,
         _next_run_at
       )
       when is_integer(max_occurrences) do
    occurrence_count < max_occurrences
  end

  defp still_active_after_run?(
         :on_date,
         %Date{} = end_date,
         _max_occurrences,
         _count,
         next_run_at
       ) do
    next_run_at && Date.compare(DateTime.to_date(next_run_at), end_date) != :gt
  end

  defp still_active_after_run?(_end_type, _end_date, _max_occurrences, _count, next_run_at) do
    not is_nil(next_run_at)
  end
end
