# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.ConnectionConfig do
  @moduledoc """
  Behaviour for connectors to expose their connection configuration requirements.

  This enables any UI surface (admin dashboards, platform-embedded components)
  to dynamically render appropriate configuration forms without writing
  surface-specific or connector-specific UI code.

  The schema is surface-agnostic: the same connector definition powers forms
  in Backfill's admin UI, platform-embedded React components, or any other
  interface that needs to configure connections.

  ## Field Types

  Supported field types:

  - `:string` - Single-line text input
  - `:text` - Multi-line textarea
  - `:password` - Masked input, automatically encrypted in storage
  - `:boolean` - Checkbox
  - `:select` - Dropdown with options
  - `:url` - URL with validation
  - `:date` - Calendar date
  - `:datetime` - Date and time
  - `:number` - Numeric value with optional minimum and maximum
  - `:json` - Structured JSON value
  - `:multiselect` - Multiple selections from a set of options

  ## Example

      defmodule MyCompany.Connectors.Acme do
        @behaviour Backfill.Connectors.ConnectionConfig

        @impl true
        def connection_schema do
          [
            %{
              key: :webhook_secret,
              label: "Webhook Signing Secret",
              type: :password,
              required: true,
              help_text: "Webhook signing secret from the provider dashboard",
              validate: &validate_webhook_secret/1
            }
          ]
        end

        @impl true
        def validate_connection(attrs) do
          if is_binary(attrs.webhook_secret) and attrs.webhook_secret != "" do
            :ok
          else
            {:error, "Invalid webhook secret format"}
          end
        end

        @impl true
        def test_connection(config) do
          # Test the connection credentials
          {:ok, "Connection successful"}
        end

        @impl true
        def setup_instructions do
          "## Setup Instructions\\n\\nConfigure your Stripe webhook..."
        end

        @impl true
        def webhook_url_template do
          "https://books.example.com/webhooks/stripe/{tenant_slug}/{connection_id}"
        end
      end
  """

  @type field_type ::
          :string
          | :text
          | :password
          | :boolean
          | :select
          | :url
          | :date
          | :datetime
          | :number
          | :json
          | :multiselect

  @type field_schema :: %{
          required(:key) => atom(),
          required(:label) => String.t(),
          required(:type) => field_type(),
          optional(:required) => boolean(),
          optional(:default) => any(),
          optional(:placeholder) => String.t(),
          optional(:help_text) => String.t(),
          optional(:options) => [%{label: String.t(), value: any()}] | [{String.t(), any()}],
          optional(:validate) => (any() -> :ok | {:error, String.t()}),
          optional(:depends_on) => {atom(), any()},
          optional(:visible_if) => (map() -> boolean()),
          optional(:group) => atom(),
          optional(:min) => number(),
          optional(:max) => number(),
          optional(:rows) => pos_integer(),
          optional(:secret) => boolean()
        }

  @type field_group :: %{
          required(:key) => atom(),
          required(:label) => String.t(),
          optional(:description) => String.t(),
          optional(:order) => integer()
        }

  @doc """
  Returns the connection configuration schema as a list of field definitions.

  Called when: UI surfaces need to render configuration forms.

  Each field is a map with keys:
  - `:key` - Atom, saved to connection config
  - `:label` - String, displayed in form
  - `:type` - Field type (see module docs for supported types)
  - `:required` - Boolean, mark as required (default: false)
  - `:default` - Any, pre-filled value
  - `:placeholder` - String, placeholder text
  - `:help_text` - String, help text below field
  - `:options` - List of tuples for select fields: [{"Label", "value"}]
  - `:validate` - Function for custom validation
  - `:depends_on` - Tuple {field_key, value} for conditional display
  - `:visible_if` - Function for complex conditional display
  - `:group` - Atom, field group identifier
  """
  @callback connection_schema() :: [field_schema()]

  @doc """
  Validates connection configuration attributes.

  Called when: User submits the configuration form (before saving).

  Returns:
  - `:ok` - Validation passed
  - `{:error, %{field_key => message}}` - Field-level validation errors
  - `{:error, reason_atom, message}` - Normalized error for display/logging
  - `{:error, message}` - Legacy string error format
  """
  @callback validate_connection(attrs :: map()) ::
              :ok
              | {:error, %{optional(atom()) => String.t()}}
              | {:error, atom(), String.t()}
              | {:error, String.t()}

  @doc """
  Performs a live test of the connection credentials.

  Called when: User clicks "Test Connection" button from any UI surface.

  Note: This function may take several seconds to complete. Implementations
  should be designed to run asynchronously with a timeout (recommended 30s).

  Returns:
  - `{:ok, message}` - Test succeeded with success message
  - `{:error, %{field_key => message}}` - Field-level validation errors (misconfiguration)
  - `{:error, reason_atom, message}` - Normalized error for display/logging
  - `{:error, message}` - Legacy string error format
  """
  @callback test_connection(connection :: struct()) ::
              {:ok, String.t()}
              | {:error, %{optional(atom()) => String.t()}}
              | {:error, atom(), String.t()}
              | {:error, String.t()}

  @doc """
  Returns markdown-formatted instructions shown during setup.

  Called when: User opens configuration form in any UI surface.

  Returns:
  - String (markdown) - Setup instructions with links/formatting
  - `nil` - No special instructions needed

  Note: UI surfaces may render markdown differently (HTML in web, styled text
  in native apps, etc.) but the content remains the same.
  """
  @callback setup_instructions() :: String.t() | nil

  @doc """
  Returns webhook URL template with placeholders.

  Called when: Displayed in setup instructions across all UI surfaces.

  Supported placeholders:
  - `{tenant_slug}` - Replaced with tenant's slug
  - `{tenant_id}` - Replaced with tenant's UUID
  - `{connector}` - Replaced with connector key (e.g., "stripe")
  - `{connection_id}` - Replaced with connection's connection_id
  - `{account_id}` - Replaced with optional account_id (for Stripe Connect, etc.)

  Returns:
  - String - URL template with placeholders
  - `nil` - Connector doesn't support webhooks
  """
  @callback webhook_url_template() :: String.t() | nil

  @doc """
  (Optional) Returns the list of available import streams for this connector.

  Called when: UI surfaces need to render per-stream sync settings or allow
  users to select streams for manual/historical imports.

  Each stream is a map with:
  - `:key` - Stream key as a string (matches ImportJob.stream)
  - `:label` - Human-readable label

  Returns:
  - List of stream maps
  - Empty list `[]` - Connector does not support imports yet
  """
  @callback import_streams() :: [%{key: String.t(), label: String.t()}]

  @doc """
  (Optional) Returns field group definitions for organizing fields in UI.

  Called when: UI surfaces need to render fields in tabs, sections, or wizard steps.

  Returns:
  - List of group maps with keys: `:key`, `:label`, `:description`, `:order`
  - Empty list `[]` - No groups defined (all fields render in flat list)

  Example:
      def field_groups do
        [
          %{key: :authentication, label: "Authentication", description: "Credentials", order: 1},
          %{key: :sync_settings, label: "Sync Settings", description: "Import config", order: 2},
          %{key: :advanced, label: "Advanced", description: "Optional filters", order: 3}
        ]
      end

  Note: Fields assign themselves to groups via the `group:` option. Fields without
  a group render in a default section (typically first).
  """
  @callback field_groups() :: [field_group()]

  @doc """
  (Optional) Called after a new connection is created successfully.

  Use this to perform setup actions like registering webhook endpoints,
  fetching account metadata, or validating credentials against the remote API.

  Returns a map with optional keys:
  - `:secrets` - Additional secrets to store (encrypted), e.g. webhook signing secret
  - `:config` - Additional config to merge into connection.config, e.g. webhook endpoint ID
  - `:attrs` - Top-level connection fields to update, e.g. label

  On error, the connection will be destroyed (rollback) and the error returned to the user.
  """
  @callback on_connect(connection :: struct(), tenant :: struct(), config :: map()) ::
              {:ok,
               %{
                 optional(:secrets) => map(),
                 optional(:config) => map(),
                 optional(:attrs) => map()
               }}
              | {:error, String.t()}

  @doc """
  (Optional) Called before a connection is deleted.

  Use this to clean up remote resources like webhook endpoints.
  Errors are logged but do not block deletion.
  """
  @callback on_disconnect(connection :: struct(), tenant :: struct(), config :: map()) ::
              :ok | {:error, String.t()}

  @doc """
  (Optional) Returns a URL to view the given record in the source system's dashboard.

  Called when: UI surfaces want to display a "View in [Source]" link.

  - `source_id` — the ID in the source system (e.g., `"in_1234"`, `"cus_abc"`)
  - `opts` — keyword list with optional context (e.g., `[test_mode: true]`)

  Returns:
  - String — a full URL to the record in the source dashboard
  - `nil` — no URL can be built for this ID
  """
  @callback source_url(source_id :: String.t(), opts :: keyword()) :: String.t() | nil

  @optional_callbacks field_groups: 0,
                      import_streams: 0,
                      on_connect: 3,
                      on_disconnect: 3,
                      source_url: 2
end
