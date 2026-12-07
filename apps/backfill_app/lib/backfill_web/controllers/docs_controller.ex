# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.DocsController do
  @moduledoc """
  Serves documentation pages:
  - `GET /docs/api` — Self-contained API reference (no JS, no external resources)
  """
  use BackfillWeb, :controller

  # ── Shared styles ─────────────────────────────────────────────────

  @css """
  * { box-sizing: border-box; margin: 0; padding: 0; }
  body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; background: #f8f9fa; color: #1a1a2e; line-height: 1.6; }
  .layout { display: flex; min-height: 100vh; }
  .sidebar { width: 260px; background: #fff; border-right: 1px solid #e0e0e0; padding: 1.5rem 0; position: fixed; top: 0; left: 0; bottom: 0; overflow-y: auto; }
  .sidebar h2 { font-size: 0.75rem; text-transform: uppercase; letter-spacing: 0.05em; color: #999; padding: 0.5rem 1.25rem 0.25rem; margin-top: 0.75rem; }
  .sidebar h2:first-child { margin-top: 0; }
  .sidebar a { display: block; padding: 0.3rem 1.25rem; color: #333; text-decoration: none; font-size: 0.85rem; }
  .sidebar a:hover { background: #f0f0f0; }
  .sidebar a.active { color: #1565c0; font-weight: 600; }
  .sidebar .logo { padding: 0 1.25rem 1rem; font-weight: 700; font-size: 1.1rem; border-bottom: 1px solid #e0e0e0; margin-bottom: 0.5rem; }
  .main { margin-left: 260px; flex: 1; padding: 2rem 2.5rem; max-width: 900px; }
  h1 { font-size: 1.75rem; margin-bottom: 0.5rem; }
  .subtitle { color: #666; margin-bottom: 2rem; }
  .endpoint { background: #fff; border: 1px solid #e0e0e0; border-radius: 8px; margin-bottom: 1rem; }
  .endpoint-header { display: flex; align-items: center; gap: 0.75rem; padding: 0.75rem 1rem; cursor: pointer; }
  .endpoint-header:hover { background: #fafafa; }
  .method { font-size: 0.75rem; font-weight: 700; padding: 3px 8px; border-radius: 4px; font-family: monospace; min-width: 56px; text-align: center; }
  .method-get { background: #e3f2fd; color: #1565c0; }
  .method-post { background: #e8f5e9; color: #2e7d32; }
  .method-put { background: #fff3e0; color: #e65100; }
  .method-delete { background: #fce4ec; color: #c62828; }
  .endpoint-path { font-family: monospace; font-size: 0.9rem; color: #333; }
  .endpoint-summary { color: #666; font-size: 0.85rem; margin-left: auto; }
  .endpoint-body { padding: 0 1rem 1rem; border-top: 1px solid #f0f0f0; }
  .param-table { width: 100%; border-collapse: collapse; margin-top: 0.75rem; font-size: 0.85rem; }
  .param-table th { text-align: left; padding: 0.4rem 0.5rem; border-bottom: 2px solid #e0e0e0; color: #666; font-weight: 600; }
  .param-table td { padding: 0.4rem 0.5rem; border-bottom: 1px solid #f0f0f0; }
  .param-table code { background: #f5f5f5; padding: 1px 5px; border-radius: 3px; font-size: 0.8rem; }
  .response-codes { display: flex; gap: 0.5rem; margin-top: 0.75rem; flex-wrap: wrap; }
  .response-code { font-size: 0.75rem; padding: 2px 8px; border-radius: 4px; font-family: monospace; }
  .response-2xx { background: #e8f5e9; color: #2e7d32; }
  .response-4xx { background: #fff3e0; color: #e65100; }
  .schema-section { margin-top: 1.5rem; }
  .schema-section h3 { font-size: 1rem; margin-bottom: 0.5rem; }
  pre { background: #f5f5f5; border-radius: 6px; padding: 1rem; overflow-x: auto; font-size: 0.8rem; line-height: 1.5; }
  .tag-section { margin-bottom: 2rem; }
  .tag-section > h2 { font-size: 1.2rem; color: #333; border-bottom: 2px solid #e0e0e0; padding-bottom: 0.5rem; margin-bottom: 1rem; }
  .nav { display: flex; gap: 1rem; margin-bottom: 1.5rem; }
  .nav a { color: #1565c0; text-decoration: none; font-weight: 500; }
  .nav a:hover { text-decoration: underline; }
  .badge { font-size: 0.7rem; padding: 2px 8px; border-radius: 12px; font-weight: 500; }
  .badge-read { background: #e3f2fd; color: #1565c0; }
  .badge-write { background: #fce4ec; color: #c62828; }
  .badge-idempotent { background: #e8f5e9; color: #2e7d32; }
  .tool { background: #fff; border: 1px solid #e0e0e0; border-radius: 8px; padding: 1.25rem; margin-bottom: 0.75rem; }
  .tool-header { display: flex; align-items: center; gap: 0.75rem; margin-bottom: 0.5rem; flex-wrap: wrap; }
  .tool-name { font-weight: 600; font-size: 1rem; font-family: monospace; color: #1a1a2e; }
  .tool-desc { color: #555; font-size: 0.9rem; margin-bottom: 0.75rem; }
  details summary { cursor: pointer; font-size: 0.85rem; color: #666; font-weight: 500; }
  .category { margin-bottom: 2rem; }
  .category > h2 { font-size: 1.3rem; color: #333; border-bottom: 2px solid #e0e0e0; padding-bottom: 0.5rem; margin-bottom: 1rem; }
  .req-body { margin-top: 0.75rem; }
  .req-body h4 { font-size: 0.85rem; color: #666; margin-bottom: 0.25rem; }
  .security-note { font-size: 0.8rem; color: #999; margin-top: 0.5rem; }
  """

  # ── API Reference ─────────────────────────────────────────────────

  @spec_map Backfill.OpenAPI.Builder.build_spec()

  # render_api_html/1 escapes dynamic schema values before constructing the page.
  # sobelow_skip ["XSS.HTML"]
  def index(conn, _params) do
    html = render_api_html(@spec_map)

    html(conn, html)
  end

  defp render_api_html(spec) do
    paths = spec["paths"]
    schemas = get_in(spec, ["components", "schemas"])

    # Group paths by tag
    tag_groups = group_paths_by_tag(paths)

    sidebar_html = render_sidebar(tag_groups)
    content_html = render_api_content(tag_groups, schemas)

    """
    <!DOCTYPE html>
    <html lang="en">
    <head>
      <title>Backfill API Reference</title>
      <meta charset="utf-8" />
      <meta name="viewport" content="width=device-width, initial-scale=1" />
      <style>#{@css}</style>
    </head>
    <body>
      <div class="layout">
        #{sidebar_html}
        <div class="main">
          <div class="nav">
            <a href="/docs/api">API Reference</a>
          </div>
          <h1>Backfill API Reference</h1>
          <p class="subtitle">#{esc(spec["info"]["description"])}</p>
          #{content_html}
        </div>
      </div>
    </body>
    </html>
    """
  end

  defp group_paths_by_tag(paths) do
    paths
    |> Enum.flat_map(fn {path, methods} ->
      Enum.map(methods, fn {method, op} ->
        tag = List.first(op["tags"] || ["Other"]) || "Other"
        {tag, method, path, op}
      end)
    end)
    |> Enum.group_by(&elem(&1, 0))
    |> Enum.sort_by(fn {tag, _} -> tag end)
  end

  defp render_sidebar(tag_groups) do
    sections =
      Enum.map_join(tag_groups, "\n", fn {tag, ops} ->
        links =
          ops
          |> Enum.sort_by(fn {_, method, path, _} -> {path, method_order(method)} end)
          |> Enum.map_join("\n", fn {_, method, path, op} ->
            anchor = anchor_id(method, path)
            summary = op["summary"] || "#{String.upcase(method)} #{path}"
            ~s(<a href="##{anchor}">#{esc(summary)}</a>)
          end)

        """
        <h2>#{esc(tag)}</h2>
        #{links}
        """
      end)

    """
    <nav class="sidebar">
      <div class="logo">Backfill API</div>
      #{sections}
    </nav>
    """
  end

  defp render_api_content(tag_groups, schemas) do
    tag_sections =
      Enum.map_join(tag_groups, "\n", fn {tag, ops} ->
        endpoints =
          ops
          |> Enum.sort_by(fn {_, method, path, _} -> {path, method_order(method)} end)
          |> Enum.map_join("\n", fn {_, method, path, op} ->
            render_endpoint(method, path, op, schemas)
          end)

        """
        <section class="tag-section" id="tag-#{slug(tag)}">
          <h2>#{esc(tag)}</h2>
          #{endpoints}
        </section>
        """
      end)

    schema_section = render_schemas(schemas)

    tag_sections <> "\n" <> schema_section
  end

  defp render_endpoint(method, path, op, schemas) do
    anchor = anchor_id(method, path)
    params_html = render_parameters(op["parameters"])
    body_html = render_request_body(op["requestBody"], schemas)
    responses_html = render_responses(op["responses"])

    """
    <div class="endpoint" id="#{anchor}">
      <div class="endpoint-header">
        <span class="method method-#{method}">#{String.upcase(method)}</span>
        <span class="endpoint-path">#{esc(path)}</span>
        <span class="endpoint-summary">#{esc(op["summary"] || "")}</span>
      </div>
      <div class="endpoint-body">
        #{params_html}
        #{body_html}
        #{responses_html}
      </div>
    </div>
    """
  end

  defp render_parameters(nil), do: ""
  defp render_parameters([]), do: ""

  defp render_parameters(params) do
    rows =
      Enum.map_join(params, "\n", fn p ->
        required = if p["required"], do: "yes", else: ""
        type = get_in(p, ["schema", "type"]) || "string"

        """
        <tr>
          <td><code>#{esc(p["name"])}</code></td>
          <td>#{esc(p["in"])}</td>
          <td>#{esc(type)}</td>
          <td>#{required}</td>
          <td>#{esc(p["description"] || "")}</td>
        </tr>
        """
      end)

    """
    <table class="param-table">
      <thead><tr><th>Name</th><th>In</th><th>Type</th><th>Required</th><th>Description</th></tr></thead>
      <tbody>#{rows}</tbody>
    </table>
    """
  end

  defp render_request_body(nil, _schemas), do: ""

  defp render_request_body(%{"content" => content}, schemas) do
    case get_in(content, ["application/json", "schema"]) do
      nil ->
        ""

      %{"$ref" => ref} ->
        name = String.replace_leading(ref, "#/components/schemas/", "")
        schema = schemas[name]
        fields_table = render_schema_fields_table(schema, schemas)

        """
        <div class="req-body">
          <h4>Request Body &mdash; <code>#{esc(name)}</code></h4>
          #{fields_table}
        </div>
        """

      schema when is_map(schema) ->
        fields_table = render_schema_fields_table(schema, schemas)

        """
        <div class="req-body">
          <h4>Request Body</h4>
          #{fields_table}
        </div>
        """
    end
  end

  defp render_request_body(_, _schemas), do: ""

  defp render_schema_fields_table(nil, _schemas), do: ""

  defp render_schema_fields_table(schema, _schemas) do
    props = schema["properties"] || %{}
    required_fields = MapSet.new(schema["required"] || [])

    if map_size(props) == 0 do
      ""
    else
      rows =
        props
        |> Enum.sort_by(&elem(&1, 0))
        |> Enum.map_join("\n", fn {field, prop} ->
          type = prop["type"] || "any"
          format = if prop["format"], do: " (#{prop["format"]})", else: ""
          desc = prop["description"] || ""
          enum_note = if prop["enum"], do: "One of: #{Enum.join(prop["enum"], ", ")}", else: ""
          full_desc = [desc, enum_note] |> Enum.reject(&(&1 == "")) |> Enum.join(" — ")
          req = if MapSet.member?(required_fields, field), do: "yes", else: ""

          """
          <tr>
            <td><code>#{esc(field)}</code></td>
            <td>#{esc(type)}#{esc(format)}</td>
            <td>#{req}</td>
            <td>#{esc(full_desc)}</td>
          </tr>
          """
        end)

      """
      <table class="param-table">
        <thead><tr><th>Field</th><th>Type</th><th>Required</th><th>Description</th></tr></thead>
        <tbody>#{rows}</tbody>
      </table>
      """
    end
  end

  defp render_responses(nil), do: ""

  defp render_responses(responses) do
    codes =
      Enum.map_join(responses, " ", fn {code, resp} ->
        css =
          cond do
            String.starts_with?(code, "2") -> "response-2xx"
            true -> "response-4xx"
          end

        ~s(<span class="response-code #{css}">#{code} #{esc(resp["description"] || "")}</span>)
      end)

    ~s(<div class="response-codes">#{codes}</div>)
  end

  defp render_schemas(schemas) do
    # Only render Record schemas (the interesting ones for API consumers)
    record_schemas =
      schemas
      |> Enum.filter(fn {name, _} -> String.ends_with?(name, "Record") end)
      |> Enum.sort_by(&elem(&1, 0))

    envelope_schemas =
      schemas
      |> Enum.filter(fn {name, _} ->
        name in [
          "RecordEnvelope",
          "ListEnvelope",
          "DeletedEnvelope",
          "ErrorResponse",
          "Pagination"
        ]
      end)
      |> Enum.sort_by(&elem(&1, 0))

    all = envelope_schemas ++ record_schemas
    cards = Enum.map_join(all, "\n", &render_schema_card/1)

    """
    <section class="tag-section" id="tag-schemas">
      <h2>Schemas</h2>
      #{cards}
    </section>
    """
  end

  defp render_schema_card({name, schema}) do
    props = schema["properties"] || %{}

    rows =
      props
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map_join("\n", fn {field, prop} ->
        type = prop["type"] || "any"
        format = if prop["format"], do: " (#{prop["format"]})", else: ""
        desc = prop["description"] || ""
        enum_vals = if prop["enum"], do: "Enum: #{Enum.join(prop["enum"], ", ")}", else: ""
        full_desc = Enum.join([desc, enum_vals] |> Enum.reject(&(&1 == "")), " — ")

        """
        <tr>
          <td><code>#{esc(field)}</code></td>
          <td>#{esc(type)}#{esc(format)}</td>
          <td>#{esc(full_desc)}</td>
        </tr>
        """
      end)

    """
    <div class="endpoint" id="schema-#{slug(name)}">
      <div class="endpoint-header">
        <span class="endpoint-path">#{esc(name)}</span>
        <span class="endpoint-summary">#{esc(schema["description"] || "")}</span>
      </div>
      <div class="endpoint-body">
        <table class="param-table">
          <thead><tr><th>Field</th><th>Type</th><th>Description</th></tr></thead>
          <tbody>#{rows}</tbody>
        </table>
      </div>
    </div>
    """
  end

  # ── Helpers ───────────────────────────────────────────────────────

  defp esc(text) when is_binary(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
  end

  defp esc(text) when is_list(text), do: text |> Enum.join(" | ") |> esc()

  defp esc(nil), do: ""

  defp anchor_id(method, path) do
    "#{method}-#{slug(path)}"
  end

  defp slug(text) do
    text
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "-")
    |> String.trim("-")
  end

  defp method_order("get"), do: 0
  defp method_order("post"), do: 1
  defp method_order("put"), do: 2
  defp method_order("delete"), do: 3
  defp method_order(_), do: 4
end
