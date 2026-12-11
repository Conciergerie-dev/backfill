# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbox.DocumentApproval.Evidence do
  @moduledoc "Validates the stored approval envelope and binds its authoritative reads to a canonical command."
  alias Backfill.LedgerCI.CanonicalJSON

  @schema_version 1
  def schema_version, do: @schema_version

  @doc "Returns true only for a well-formed, content-addressed approval source envelope."
  def valid_source_evidence?(%{
        "kind" => "document_review_approval",
        "schema_version" => @schema_version,
        "state" => state,
        "digest" => digest
      })
      when is_map(state) and is_binary(digest) do
    digest == CanonicalJSON.sha256(%{"document_review_approval" => state}) and
      valid_source_state?(state)
  end

  def valid_source_evidence?(_evidence), do: false

  @doc "Validates approval evidence against the exact canonical command selected by a codec."
  @spec valid_command_source_evidence?(map(), String.t(), map(), map(), map()) :: boolean()
  def valid_command_source_evidence?(
        evidence,
        kind,
        input_payload,
        effective_payload,
        target_locator
      )
      when kind in ["invoice", "expense"] and is_map(input_payload) and
             is_map(effective_payload) and is_map(target_locator) do
    with true <- valid_source_evidence?(evidence),
         %{"state" => state} <- evidence,
         true <- state["document_kind"] == kind,
         true <-
           state["command"] == %{
             "action" => "create",
             "expected_base_content_hash" => nil,
             "expected_base_version_id" => nil,
             "payload_digest" => CanonicalJSON.sha256(input_payload),
             "resource" => "finance.#{kind}",
             "surface" => "ui",
             "target_locator" => target_locator
           },
         true <- state["reviewed_payload_digest"] == CanonicalJSON.sha256(input_payload),
         true <-
           state["target"] == %{"locator" => target_locator, "expected_head" => nil},
         true <- authoritative_reads_match?(kind, input_payload, state["authoritative_reads"]),
         true <- authoritative_reads_match?(kind, effective_payload, state["authoritative_reads"]) do
      true
    else
      _mismatch -> false
    end
  end

  def valid_command_source_evidence?(
        _evidence,
        _kind,
        _input_payload,
        _effective_payload,
        _target_locator
      ),
      do: false

  defp valid_source_state?(state) do
    kind = state["document_kind"]
    tenant_id = state["tenant_id"]
    upload_id = state["upload_id"]

    valid_source_identity?(state, kind, tenant_id, upload_id) and
      state["actor"]["tenant_id"] == tenant_id and
      valid_file_evidence?(state["file"], upload_id) and
      valid_extraction_evidence?(state["extraction"]) and
      valid_actor_evidence?(state["actor"]) and
      valid_source_binding?(state["source"], state) and
      valid_source_command?(state, kind, tenant_id)
  end

  defp valid_source_identity?(state, kind, tenant_id, upload_id) do
    kind in ["invoice", "expense"] and valid_uuid?(tenant_id) and
      valid_uuid?(state["task_id"]) and valid_digest?(state["task_authority_digest"]) and
      valid_uuid?(upload_id)
  end

  defp valid_source_command?(state, kind, tenant_id) do
    valid_digest?(state["reviewed_payload_digest"]) and
      valid_authoritative_reads?(kind, tenant_id, state["authoritative_reads"]) and
      valid_target_evidence?(state["target"]) and valid_command_binding?(state["command"], kind) and
      state["command"]["payload_digest"] == state["reviewed_payload_digest"] and
      state["command"]["target_locator"] == state["target"]["locator"] and
      valid_digest?(state["command_key_digest"])
  end

  defp valid_file_evidence?(file, upload_id) when is_map(file) do
    file["upload_id"] == upload_id and is_binary(file["filename"]) and file["filename"] != "" and
      is_binary(file["content_type"]) and file["content_type"] != "" and
      is_integer(file["byte_size"]) and file["byte_size"] >= 0 and valid_digest?(file["sha256"]) and
      valid_digest?(file["storage_path_digest"])
  end

  defp valid_file_evidence?(_file, _upload_id), do: false

  defp valid_extraction_evidence?(extraction) when is_map(extraction) do
    model = extraction["model"]

    extraction["schema_version"] == @schema_version and is_binary(model) and model != "" and
      extraction["model_digest"] == CanonicalJSON.sha256(%{"model" => model}) and
      valid_digest?(extraction["schema_digest"]) and valid_digest?(extraction["result_digest"])
  end

  defp valid_extraction_evidence?(_extraction), do: false

  defp valid_actor_evidence?(actor) when is_map(actor) do
    valid_uuid?(actor["tenant_id"]) and valid_uuid?(actor["user_id"]) and
      valid_uuid?(actor["tenant_user_id"]) and
      actor["membership_role"] in ["admin", "accountant", "member"] and
      actor["membership_status"] == "accepted" and
      is_binary(actor["request_id"]) and actor["request_id"] != "" and
      valid_digest?(actor["session_digest"])
  end

  defp valid_actor_evidence?(_actor), do: false

  defp valid_authoritative_reads?(kind, tenant_id, reads) when is_map(reads) do
    party_key = if kind == "invoice", do: "customer", else: "vendor"

    accounts_valid? =
      is_list(reads["accounts"]) and
        Enum.all?(reads["accounts"], fn account ->
          is_map(account) and valid_uuid?(account["account_id"]) and
            account["tenant_id"] == tenant_id and account["active"] == true
        end)

    Enum.all?([
      accounts_valid?,
      reads["accounts"] != [],
      is_list(reads["account_ids"]),
      reads["account_ids"] != [],
      reads["account_ids"] == Enum.sort(Enum.uniq(reads["account_ids"])),
      Enum.map(reads["accounts"], & &1["account_id"]) == reads["account_ids"],
      is_list(reads["lines"]),
      reads["lines"] != [],
      Enum.all?(reads["lines"], &valid_line_read?/1),
      valid_header_reads?(kind, reads["header_accounts"]),
      valid_party_read?(reads[party_key], tenant_id)
    ])
  end

  defp valid_authoritative_reads?(_kind, _tenant_id, _reads), do: false

  defp valid_party_read?(%{"lookup" => lookup, "record" => nil}, _tenant_id)
       when is_map(lookup),
       do: party_lookup?(lookup)

  defp valid_party_read?(%{"lookup" => lookup, "record" => record}, tenant_id)
       when is_map(lookup) and is_map(record) do
    party_lookup?(lookup) and valid_uuid?(record["id"]) and record["tenant_id"] == tenant_id and
      is_binary(record["name"]) and record["name"] != "" and
      lookup["id"] in [nil, record["id"]]
  end

  defp valid_party_read?(_read, _tenant_id), do: false

  defp party_lookup?(%{"id" => id, "name_or_source_id" => name}) do
    (id in [nil, ""] or valid_uuid?(id)) and (name in [nil, ""] or is_binary(name)) and
      not (id not in [nil, ""] and name not in [nil, ""])
  end

  defp party_lookup?(_lookup), do: false

  defp valid_target_evidence?(%{
         "locator" => %{
           "connection_id" => connection_id,
           "source_system" => "ui",
           "source_id" => source_id
         },
         "expected_head" => nil
       }) do
    valid_uuid?(connection_id) and is_binary(source_id) and source_id != ""
  end

  defp valid_target_evidence?(_target), do: false

  defp valid_source_binding?(source, state) when is_map(source) do
    task = source["task"]

    is_map(task) and task["id"] == state["task_id"] and
      task["tenant_id"] == state["tenant_id"] and task["task_type"] == "document_review" and
      task["source_type"] == "upload" and task["source_id"] == state["upload_id"] and
      source["authority_digest"] == state["task_authority_digest"] and
      source["file_digest"] == CanonicalJSON.sha256(state["file"]) and
      source["extraction_digest"] == CanonicalJSON.sha256(state["extraction"])
  end

  defp valid_source_binding?(_source, _state), do: false

  defp valid_command_binding?(command, kind) when is_map(command) do
    command["resource"] == "finance.#{kind}" and command["action"] == "create" and
      command["surface"] == "ui" and valid_digest?(command["payload_digest"]) and
      valid_target_evidence?(%{
        "locator" => command["target_locator"],
        "expected_head" => nil
      }) and is_nil(command["expected_base_version_id"]) and
      is_nil(command["expected_base_content_hash"])
  end

  defp valid_command_binding?(_command, _kind), do: false

  defp valid_line_read?(%{
         "ordinal" => ordinal,
         "line_key" => line_key,
         "account_id" => account_id
       }) do
    # Fork: a tax line reads no account; a charge line without one is refused at authorization.
    is_integer(ordinal) and ordinal >= 0 and is_binary(line_key) and line_key != "" and
      (is_nil(account_id) or valid_uuid?(account_id))
  end

  defp valid_line_read?(_read), do: false

  defp valid_header_reads?("invoice", %{} = headers), do: map_size(headers) == 0

  defp valid_header_reads?("expense", %{
         "expense_account_id" => expense_account_id,
         "payment_account_id" => payment_account_id
       }) do
    valid_uuid?(expense_account_id) and valid_uuid?(payment_account_id)
  end

  defp valid_header_reads?(_kind, _headers), do: false

  defp authoritative_reads_match?(kind, payload, reads) when is_map(reads) do
    account_field = if kind == "invoice", do: "account_id", else: "expense_account_id"
    lines = Map.get(payload, "lines", [])

    expected_lines =
      lines
      |> Enum.with_index()
      |> Enum.map(fn {line, ordinal} ->
        %{
          "ordinal" => ordinal,
          "line_key" => Map.get(line, "line_key"),
          "account_id" => Map.get(line, account_field)
        }
      end)

    header_accounts =
      if kind == "expense" do
        %{
          "expense_account_id" => Map.get(payload, "expense_account_id"),
          "payment_account_id" => Map.get(payload, "payment_account_id")
        }
      else
        %{}
      end

    header_account_ids = Map.values(header_accounts)

    expected_account_ids =
      (header_account_ids ++ Enum.map(expected_lines, & &1["account_id"]))
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.sort()

    party_key = if kind == "invoice", do: "customer", else: "vendor"
    party_id_key = if kind == "invoice", do: "customer_id", else: "vendor_id"
    party_name_key = if kind == "invoice", do: "customer_name", else: "vendor_name"

    reads["lines"] == expected_lines and reads["header_accounts"] == header_accounts and
      reads["account_ids"] == expected_account_ids and
      party_read_matches?(reads[party_key], payload[party_id_key], payload[party_name_key])
  end

  defp authoritative_reads_match?(_kind, _payload, _reads), do: false

  defp party_read_matches?(%{"lookup" => lookup, "record" => nil}, id, name) do
    id in [nil, ""] and lookup["id"] in [nil, ""] and
      lookup["name_or_source_id"] in [nil, "", name]
  end

  defp party_read_matches?(%{"lookup" => lookup, "record" => record}, id, name)
       when is_map(record) do
    record["id"] == id and record["name"] == name and
      (lookup["id"] == id or
         (lookup["id"] in [nil, ""] and lookup["name_or_source_id"] == name))
  end

  defp party_read_matches?(_read, _id, _name), do: false

  defp valid_uuid?(value), do: match?({:ok, _uuid}, Ecto.UUID.cast(value))

  defp valid_digest?(value) when is_binary(value),
    do: String.match?(value, ~r/\A[0-9a-f]{64}\z/)

  defp valid_digest?(_value), do: false
end
