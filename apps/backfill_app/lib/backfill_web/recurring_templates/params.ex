# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.RecurringTemplates.Params do
  @moduledoc false

  alias Backfill.JsonEncoders

  @weekdays %{
    "sunday" => 0,
    "sun" => 0,
    "monday" => 1,
    "mon" => 1,
    "tuesday" => 2,
    "tue" => 2,
    "wednesday" => 3,
    "wed" => 3,
    "thursday" => 4,
    "thu" => 4,
    "friday" => 5,
    "fri" => 5,
    "saturday" => 6,
    "sat" => 6
  }

  @months %{
    "january" => 1,
    "jan" => 1,
    "february" => 2,
    "feb" => 2,
    "march" => 3,
    "mar" => 3,
    "april" => 4,
    "apr" => 4,
    "may" => 5,
    "june" => 6,
    "jun" => 6,
    "july" => 7,
    "jul" => 7,
    "august" => 8,
    "aug" => 8,
    "september" => 9,
    "sep" => 9,
    "october" => 10,
    "oct" => 10,
    "november" => 11,
    "nov" => 11,
    "december" => 12,
    "dec" => 12
  }

  def input_schema do
    %{
      "type" => "object",
      "properties" => %{
        "name" => %{"type" => "string", "description" => "Human-readable recurrence name"},
        "entity_type" => %{
          "type" => "string",
          "enum" => ["invoice", "vendor_bill"],
          "description" => "Document type to create on each run"
        },
        "mode" => %{
          "type" => "string",
          "enum" => ["scheduled", "reminder"],
          "description" => "scheduled creates each run; reminder creates a draft for review"
        },
        "frequency" => %{
          "type" => "string",
          "enum" => ["daily", "weekly", "monthly", "yearly"],
          "description" => "Friendly schedule frequency. Ignored when schedule is supplied."
        },
        "time_of_day" => %{
          "type" => "string",
          "description" => "UTC time in HH:MM, default 09:00"
        },
        "day_of_week" => %{
          "type" => "string",
          "description" => "Weekly schedule day, e.g. monday"
        },
        "day_of_month" => %{
          "type" => "integer",
          "description" => "Monthly/yearly schedule day, 1-31"
        },
        "month" => %{
          "type" => "string",
          "description" => "Yearly schedule month name or number"
        },
        "schedule" => %{
          "type" => "string",
          "description" => "Advanced cron expression override"
        },
        "start_date" => %{"type" => "string", "format" => "date"},
        "end_type" => %{
          "type" => "string",
          "enum" => ["never", "on_date", "after_count"]
        },
        "end_date" => %{"type" => "string", "format" => "date"},
        "max_occurrences" => %{"type" => "integer", "minimum" => 1},
        "document_payload" => %{
          "type" => "object",
          "description" =>
            "Canonical invoice or vendor bill payload. Agents should build this from the matching create_invoice/create_vendor_bill schema.",
          "additionalProperties" => true
        },
        "payload" => %{
          "type" => "object",
          "description" => "Alias for document_payload",
          "additionalProperties" => true
        }
      },
      "required" => ["name", "entity_type", "document_payload"]
    }
  end

  def build_attrs(params) when is_map(params) do
    with {:ok, name} <- fetch_string(params, "name"),
         {:ok, entity_type} <- parse_entity_type(params["entity_type"]),
         {:ok, mode} <- parse_mode(Map.get(params, "mode", "scheduled")),
         {:ok, schedule} <- schedule_from_params(params),
         {:ok, payload} <- fetch_payload(params),
         {:ok, start_date} <- parse_date(params["start_date"], "start_date"),
         {:ok, end_type} <- parse_end_type(Map.get(params, "end_type", "never")),
         {:ok, end_date} <- parse_date(params["end_date"], "end_date"),
         {:ok, max_occurrences} <- parse_integer(params["max_occurrences"], "max_occurrences") do
      attrs =
        %{
          name: name,
          entity_type: entity_type,
          mode: mode,
          schedule: schedule,
          payload: payload,
          start_date: start_date,
          end_type: end_type,
          end_date: end_date,
          max_occurrences: max_occurrences
        }
        |> Enum.reject(fn {_key, value} -> is_nil(value) end)
        |> Map.new()

      {:ok, attrs}
    end
  end

  def serialize(template) do
    %{
      "id" => template.id,
      "name" => template.name,
      "entity_type" => atom_string(template.entity_type),
      "mode" => atom_string(template.mode),
      "schedule" => template.schedule,
      "schedule_label" => schedule_label(template.schedule),
      "payload" => JsonEncoders.to_json_safe(template.payload || %{}),
      "next_run_at" => format_datetime(template.next_run_at),
      "last_run_at" => format_datetime(template.last_run_at),
      "start_date" => format_date(template.start_date),
      "end_type" => atom_string(template.end_type),
      "end_date" => format_date(template.end_date),
      "max_occurrences" => template.max_occurrences,
      "occurrence_count" => template.occurrence_count,
      "active" => template.active,
      "created_at" => format_datetime(template.inserted_at),
      "updated_at" => format_datetime(template.updated_at)
    }
  end

  def schedule_label(nil), do: "Not scheduled"
  def schedule_label("0 9 1 * *"), do: "Monthly on day 1 at 09:00 UTC"

  def schedule_label(schedule) when is_binary(schedule) do
    case String.split(schedule, " ") do
      [minute, hour, "*", "*", "*"] ->
        "Daily at #{pad_time(hour, minute)} UTC"

      [minute, hour, "*", "*", weekday] ->
        "Weekly on #{weekday_label(weekday)} at #{pad_time(hour, minute)} UTC"

      [minute, hour, day, "*", "*"] ->
        "Monthly on day #{day} at #{pad_time(hour, minute)} UTC"

      [minute, hour, day, month, "*"] ->
        "Yearly on #{month_label(month)} #{day} at #{pad_time(hour, minute)} UTC"

      _ ->
        schedule
    end
  end

  defp fetch_string(params, key) do
    case params[key] do
      value when is_binary(value) ->
        value = String.trim(value)

        if value == "" do
          {:error, "#{key} is required"}
        else
          {:ok, value}
        end

      _ ->
        {:error, "#{key} is required"}
    end
  end

  defp fetch_payload(params) do
    payload = params["document_payload"] || params["payload"]

    case payload do
      %{} -> {:ok, stringify_keys(payload)}
      _ -> {:error, "document_payload must be an object"}
    end
  end

  defp parse_entity_type("invoice"), do: {:ok, :invoice}
  defp parse_entity_type("vendor_bill"), do: {:ok, :vendor_bill}
  defp parse_entity_type(_), do: {:error, "entity_type must be invoice or vendor_bill"}

  defp parse_mode(nil), do: {:ok, :scheduled}
  defp parse_mode("scheduled"), do: {:ok, :scheduled}
  defp parse_mode("reminder"), do: {:ok, :reminder}
  defp parse_mode(_), do: {:error, "mode must be scheduled or reminder"}

  defp parse_end_type(nil), do: {:ok, :never}
  defp parse_end_type("never"), do: {:ok, :never}
  defp parse_end_type("on_date"), do: {:ok, :on_date}
  defp parse_end_type("after_count"), do: {:ok, :after_count}
  defp parse_end_type(_), do: {:error, "end_type must be never, on_date, or after_count"}

  defp schedule_from_params(%{"schedule" => schedule}) when is_binary(schedule) do
    schedule = String.trim(schedule)

    if schedule == "" do
      {:error, "schedule cannot be blank"}
    else
      {:ok, schedule}
    end
  end

  defp schedule_from_params(params) do
    case Map.get(params, "frequency", "monthly") do
      "daily" -> daily_schedule(params)
      "weekly" -> weekly_schedule(params)
      "monthly" -> monthly_schedule(params)
      "yearly" -> yearly_schedule(params)
      _ -> {:error, "frequency must be daily, weekly, monthly, or yearly"}
    end
  end

  defp daily_schedule(params) do
    with {:ok, {hour, minute}} <- parse_time(params["time_of_day"]) do
      {:ok, "#{minute} #{hour} * * *"}
    end
  end

  defp weekly_schedule(params) do
    with {:ok, {hour, minute}} <- parse_time(params["time_of_day"]),
         {:ok, weekday} <- parse_weekday(Map.get(params, "day_of_week", "monday")) do
      {:ok, "#{minute} #{hour} * * #{weekday}"}
    end
  end

  defp monthly_schedule(params) do
    with {:ok, {hour, minute}} <- parse_time(params["time_of_day"]),
         {:ok, day} <-
           parse_integer_in_range(Map.get(params, "day_of_month", 1), "day_of_month", 1, 31) do
      {:ok, "#{minute} #{hour} #{day} * *"}
    end
  end

  defp yearly_schedule(params) do
    with {:ok, {hour, minute}} <- parse_time(params["time_of_day"]),
         {:ok, day} <-
           parse_integer_in_range(Map.get(params, "day_of_month", 1), "day_of_month", 1, 31),
         {:ok, month} <- parse_month(Map.get(params, "month", 1)) do
      {:ok, "#{minute} #{hour} #{day} #{month} *"}
    end
  end

  defp parse_time(nil), do: {:ok, {9, 0}}

  defp parse_time(value) when is_binary(value) do
    case String.split(value, ":") do
      [hour, minute] ->
        with {:ok, hour} <- parse_integer_in_range(hour, "time_of_day hour", 0, 23),
             {:ok, minute} <- parse_integer_in_range(minute, "time_of_day minute", 0, 59) do
          {:ok, {hour, minute}}
        end

      _ ->
        {:error, "time_of_day must be HH:MM"}
    end
  end

  defp parse_time(_), do: {:error, "time_of_day must be HH:MM"}

  defp parse_weekday(value) when is_integer(value) and value in 0..6, do: {:ok, value}

  defp parse_weekday(value) when is_binary(value) do
    normalized = value |> String.trim() |> String.downcase()

    case Integer.parse(normalized) do
      {integer, ""} when integer in 0..6 -> {:ok, integer}
      _ -> Map.fetch(@weekdays, normalized) |> map_fetch_result("day_of_week is invalid")
    end
  end

  defp parse_weekday(_), do: {:error, "day_of_week is invalid"}

  defp parse_month(value) when is_integer(value) and value in 1..12, do: {:ok, value}

  defp parse_month(value) when is_binary(value) do
    normalized = value |> String.trim() |> String.downcase()

    case Integer.parse(normalized) do
      {integer, ""} when integer in 1..12 -> {:ok, integer}
      _ -> Map.fetch(@months, normalized) |> map_fetch_result("month is invalid")
    end
  end

  defp parse_month(_), do: {:error, "month is invalid"}

  defp parse_date(nil, _field), do: {:ok, nil}
  defp parse_date("", _field), do: {:ok, nil}

  defp parse_date(value, field) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> {:ok, date}
      _ -> {:error, "#{field} must be YYYY-MM-DD"}
    end
  end

  defp parse_date(_value, field), do: {:error, "#{field} must be YYYY-MM-DD"}

  defp parse_integer(nil, _field), do: {:ok, nil}
  defp parse_integer("", _field), do: {:ok, nil}
  defp parse_integer(value, field), do: parse_integer_in_range(value, field, 1, 1_000_000)

  defp parse_integer_in_range(value, field, min, max) when is_integer(value) do
    if value in min..max do
      {:ok, value}
    else
      {:error, "#{field} must be between #{min} and #{max}"}
    end
  end

  defp parse_integer_in_range(value, field, min, max) when is_binary(value) do
    case Integer.parse(value) do
      {integer, ""} -> parse_integer_in_range(integer, field, min, max)
      _ -> {:error, "#{field} must be a number"}
    end
  end

  defp parse_integer_in_range(_value, field, _min, _max),
    do: {:error, "#{field} must be a number"}

  defp stringify_keys(%{} = map) do
    Map.new(map, fn {key, value} -> {to_string(key), stringify_keys(value)} end)
  end

  defp stringify_keys(value) when is_list(value), do: Enum.map(value, &stringify_keys/1)
  defp stringify_keys(value), do: value

  defp map_fetch_result({:ok, value}, _message), do: {:ok, value}
  defp map_fetch_result(:error, message), do: {:error, message}

  defp atom_string(nil), do: nil
  defp atom_string(value) when is_atom(value), do: Atom.to_string(value)
  defp atom_string(value), do: to_string(value)

  defp format_datetime(nil), do: nil
  defp format_datetime(%DateTime{} = datetime), do: DateTime.to_iso8601(datetime)
  defp format_datetime(%NaiveDateTime{} = datetime), do: NaiveDateTime.to_iso8601(datetime)

  defp format_date(nil), do: nil
  defp format_date(%Date{} = date), do: Date.to_iso8601(date)

  defp pad_time(hour, minute) do
    "#{String.pad_leading(hour, 2, "0")}:#{String.pad_leading(minute, 2, "0")}"
  end

  defp weekday_label(value), do: value |> weekday_name() |> String.capitalize()
  defp weekday_name("0"), do: "sunday"
  defp weekday_name("1"), do: "monday"
  defp weekday_name("2"), do: "tuesday"
  defp weekday_name("3"), do: "wednesday"
  defp weekday_name("4"), do: "thursday"
  defp weekday_name("5"), do: "friday"
  defp weekday_name("6"), do: "saturday"
  defp weekday_name(value), do: value

  defp month_label(value), do: value |> month_name() |> String.capitalize()
  defp month_name("1"), do: "january"
  defp month_name("2"), do: "february"
  defp month_name("3"), do: "march"
  defp month_name("4"), do: "april"
  defp month_name("5"), do: "may"
  defp month_name("6"), do: "june"
  defp month_name("7"), do: "july"
  defp month_name("8"), do: "august"
  defp month_name("9"), do: "september"
  defp month_name("10"), do: "october"
  defp month_name("11"), do: "november"
  defp month_name("12"), do: "december"
  defp month_name(value), do: value
end
