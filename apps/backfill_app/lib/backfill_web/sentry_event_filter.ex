# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.SentryEventFilter do
  @moduledoc """
  Limits request and trace context before Sentry events leave the server.

  Request bodies, cookies, query strings, client identifiers, and arbitrary trace
  attributes are omitted. Known route templates, status, timing, trace IDs, user
  UUIDs, stacktraces, and application error messages remain available.
  """

  alias BackfillWeb.Router
  alias Sentry.Interfaces.Request

  @request_headers ~w(accept content-type content-length)
  @request_env ~w(SERVER_NAME SERVER_PORT REQUEST_ID)
  @request_identifiers ~w(
    user_agent user-agent user_agent.original ip_address peer_ip remote_ip
    client.address network.peer.address x-forwarded-for x-real-ip forwarded referer
  )
  @http_methods ~w(GET HEAD POST PUT PATCH DELETE OPTIONS CONNECT TRACE)
  @trace_operations ~w(http.server http.client db queue.process)
  @trace_attributes ~w(
    http.request.method http.method http.response.status_code http.status_code
    network.protocol.name network.protocol.version
    db.system db.operation db.operation.name db.sql.table
    messaging.system oban.job.id oban.job.worker oban.job.queue oban.job.state
    oban.job.attempt oban.job.max_attempts
  )

  @spec before_send(Sentry.Event.t() | Sentry.Transaction.t()) ::
          Sentry.Event.t() | Sentry.Transaction.t()
  def before_send(event) do
    event
    |> scrub_request()
    |> scrub_user()
    |> scrub_extra()
    |> scrub_breadcrumbs()
    |> scrub_traces()
  end

  defp scrub_request(%{request: request} = event) when is_map(request) do
    fields =
      %{
        method: safe_method(Map.get(request, :method)),
        url: route_path(Map.get(request, :url), Map.get(request, :method)),
        data: nil,
        cookies: nil,
        query_string: nil,
        headers: allow_fields(Map.get(request, :headers), @request_headers),
        env: allow_fields(Map.get(request, :env), @request_env)
      }

    request =
      if is_struct(request, Request),
        do: struct(Request, fields),
        else: fields

    %{event | request: request}
  end

  defp scrub_request(event), do: event

  defp allow_fields(fields, allowed) when is_map(fields) do
    Map.filter(fields, fn {key, value} ->
      to_string(key) in allowed and (is_binary(value) or is_number(value))
    end)
  end

  defp allow_fields(_fields, _allowed), do: %{}

  defp route_path(url, method) when is_binary(url) do
    with {:ok, %URI{path: path}} when is_binary(path) <- URI.new(url),
         %{route: route} <-
           Phoenix.Router.route_info(Router, safe_method(method), path, "localhost") do
      route
    else
      _ -> "/[UNMATCHED]"
    end
  rescue
    ArgumentError -> "/[UNMATCHED]"
  end

  defp route_path(_url, _method), do: "/[UNMATCHED]"

  defp safe_method(method) when method in @http_methods, do: method
  defp safe_method(_method), do: "GET"

  defp scrub_user(%{user: user} = event) when is_map(user) do
    %{event | user: Map.take(user, [:id, "id"])}
  end

  defp scrub_user(event), do: event

  defp scrub_extra(%{extra: extra} = event) when is_map(extra) do
    # Sentry.LiveViewHook stores the user agent here as well as request context.
    %{event | extra: Map.reject(extra, fn {key, _} -> to_string(key) in @request_identifiers end)}
  end

  defp scrub_extra(event), do: event

  defp scrub_breadcrumbs(%{breadcrumbs: breadcrumbs} = event) when is_list(breadcrumbs) do
    %{event | breadcrumbs: Enum.map(breadcrumbs, &scrub_breadcrumb/1)}
  end

  defp scrub_breadcrumbs(event), do: event

  defp scrub_breadcrumb(breadcrumb) when is_map(breadcrumb) do
    breadcrumb =
      case Map.get(breadcrumb, :category) do
        "web.live_view.params" ->
          Map.put(breadcrumb, :message, route_path(Map.get(breadcrumb, :message), "GET"))

        "web.live_view.info" ->
          Map.put(breadcrumb, :message, "LiveView message received")

        _ ->
          breadcrumb
      end

    # LiveView breadcrumbs duplicate navigation URLs and received messages in
    # their text, and request params in data. Sanitize both copies.
    case Map.get(breadcrumb, :data) do
      data when is_map(data) ->
        %{breadcrumb | data: allow_fields(data, ~w(status_code status duration))}

      _ ->
        breadcrumb
    end
  end

  defp scrub_breadcrumb(breadcrumb), do: breadcrumb

  defp scrub_traces(event) do
    event =
      case event do
        %{contexts: %{trace: trace} = contexts} when is_map(trace) ->
          %{event | contexts: %{contexts | trace: scrub_span(trace)}}

        _ ->
          event
      end

    event =
      case event do
        %{spans: spans} when is_list(spans) ->
          %{event | spans: Enum.map(spans, &scrub_span/1)}

        _ ->
          event
      end

    case event do
      %Sentry.Transaction{} ->
        trace = get_in(event.contexts || %{}, [:trace]) || %{}

        %{
          event
          | transaction: Map.get(trace, :description, "operation"),
            data: nil,
            tags: %{}
        }

      _ ->
        event
    end
  end

  defp scrub_span(span) when is_map(span) do
    data = scrub_trace_data(Map.get(span, :data))
    operation = Map.get(span, :op)
    operation = if operation in @trace_operations, do: operation, else: "operation"

    description =
      case data do
        %{"url.path" => path} ->
          method = Map.get(data, "http.request.method") || Map.get(data, "http.method")
          "#{safe_method(method)} #{path}"

        %{"oban.job.worker" => worker} when operation == "queue.process" ->
          worker

        _ ->
          operation
      end

    span
    |> Map.put(:op, operation)
    |> Map.put(:description, description)
    |> Map.put(:data, data)
    |> Map.replace(:tags, %{})
  end

  defp scrub_span(_span), do: %{}

  defp scrub_trace_data(data) when is_map(data) do
    method = Map.get(data, "http.request.method") || Map.get(data, "http.method")
    safe_data = allow_fields(data, @trace_attributes)

    Enum.reduce(["url.path", "http.route"], safe_data, fn key, acc ->
      case Map.fetch(data, key) do
        {:ok, path} -> Map.put(acc, key, route_path(path, method))
        :error -> acc
      end
    end)
  end

  defp scrub_trace_data(_data), do: %{}
end
