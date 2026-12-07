# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.PrVerification do
  @moduledoc "Selects, executes, and summarizes conservative PR verification suites."

  alias Backfill.Testing.{JsonSchema, Paths, ScenarioRegistry}

  @profiles ~w(auto fast standard migration connector deep nightly)
  @suite_order ~w(scenario migration connector browser)
  @blocking_statuses ~w(failed error quarantined)
  @profile_suites %{
    "fast" => ["scenario"],
    "standard" => ["scenario"],
    "migration" => ["scenario", "migration"],
    "connector" => ["scenario", "connector"],
    "deep" => ["scenario", "migration", "connector", "browser"],
    "nightly" => ["scenario", "migration", "connector", "browser"]
  }

  @type command_check :: %{
          id: String.t(),
          owner: String.t(),
          executable: String.t(),
          args: [String.t()],
          env: [{String.t(), String.t()}]
        }

  @spec profiles() :: [String.t()]
  def profiles, do: @profiles

  @spec load_impact_map!() :: map()
  def load_impact_map! do
    :backfill_core
    |> Application.app_dir("priv/testing/pr_impact_map.json")
    |> read_json!()
  end

  @spec select([String.t()], map(), String.t()) :: map()
  def select(changed_files, impact_map \\ load_impact_map!(), requested_profile \\ "auto") do
    unless requested_profile in @profiles do
      raise ArgumentError,
            "unknown profile #{requested_profile}; expected #{Enum.join(@profiles, ", ")}"
    end

    matched_rules =
      impact_map["rules"]
      |> Enum.filter(fn rule -> Enum.any?(changed_files, &matches_rule?(&1, rule)) end)

    default = impact_map["default"]

    required = merge_selection(default, matched_rules)

    selected =
      if requested_profile == "auto" do
        required
      else
        explicit_selection(requested_profile, default, matched_rules)
      end

    selected
    |> Map.put("omitted_suites", required["suites"] -- selected["suites"])
    |> Map.put("omitted_scenarios", required["scenarios"] -- selected["scenarios"])
    |> Map.put("requested_profile", requested_profile)
    |> Map.put("changed_files", Enum.sort(changed_files))
    |> Map.put("reasons", Enum.map(matched_rules, & &1["id"]))
  end

  @doc "Selects the checks for a revision without running them."
  @spec plan(keyword()) :: map()
  def plan(opts) do
    root = Keyword.get(opts, :root, Paths.project_root())
    base_ref = Keyword.get(opts, :base, "origin/main")
    profile = Keyword.get(opts, :profile, "auto")
    git_runner = Keyword.get(opts, :git_runner, &default_git_runner(&1, root))

    changed_files =
      Keyword.get_lazy(opts, :changed_files, fn ->
        # Include the removed path when a file moves out of a watched directory.
        git_value!(git_runner, ["diff", "--no-renames", "--name-only", "#{base_ref}...HEAD"])
        |> String.split("\n", trim: true)
      end)

    select(changed_files, Keyword.get(opts, :impact_map, load_impact_map!()), profile)
  end

  @spec verify(keyword()) :: {:ok, map()} | {:error, map()}
  def verify(opts) do
    started_at = Keyword.get(opts, :started_at, DateTime.utc_now())
    root = Keyword.get(opts, :root, Paths.project_root())
    base_ref = Keyword.get(opts, :base, "origin/main")

    evidence_dir =
      opts
      |> Keyword.get(:evidence_dir, Path.join(root, "tmp/pr-evidence"))
      |> Path.expand(root)

    git_runner = Keyword.get(opts, :git_runner, &default_git_runner(&1, root))

    base_sha =
      Keyword.get_lazy(opts, :base_sha, fn ->
        git_value!(git_runner, ["merge-base", base_ref, "HEAD"])
      end)

    head_sha =
      Keyword.get_lazy(opts, :head_sha, fn -> git_value!(git_runner, ["rev-parse", "HEAD"]) end)

    selection = plan(opts)
    flake_policy = Keyword.get(opts, :flake_policy, load_flake_policy!())
    command_runner = Keyword.get(opts, :command_runner, &default_command_runner(&1, root))
    release? = Keyword.get(opts, :release?, false)

    File.mkdir_p!(Path.join(evidence_dir, "logs"))

    policy_check = flake_policy_check(flake_policy)

    checks =
      selection
      |> commands(evidence_dir, base_ref)
      |> Enum.map(&run_check(&1, command_runner, evidence_dir, flake_policy))

    all_checks = [policy_check, coverage_check(selection) | checks]
    finished_at = Keyword.get(opts, :finished_at, DateTime.utc_now())

    status =
      if Enum.any?(all_checks, &(&1["status"] in @blocking_statuses)),
        do: "failed",
        else: "passed"

    comparison = compare(all_checks, Keyword.get(opts, :compare))

    manifest = %{
      "schema_version" => 1,
      "run_id" => "pr-#{String.slice(head_sha, 0, 12)}-#{System.unique_integer([:positive])}",
      "status" => status,
      "started_at" => DateTime.to_iso8601(started_at),
      "finished_at" => DateTime.to_iso8601(finished_at),
      "base" => %{"ref" => base_ref, "sha" => base_sha},
      "head" => %{"sha" => head_sha},
      "selection" => selection,
      "checks" => all_checks,
      "comparison" => comparison,
      "retention" => %{
        "class" => if(release?, do: "release", else: "pull_request"),
        "days" => if(release?, do: 365, else: 14)
      },
      "flake_policy" => %{
        "reruns_allowed" => flake_policy["reruns_allowed"],
        "quarantines" => flake_policy["quarantines"]
      }
    }

    write_evidence!(manifest, evidence_dir)

    if status == "passed", do: {:ok, manifest}, else: {:error, manifest}
  end

  @spec markdown(map()) :: String.t()
  def markdown(manifest) do
    selection = manifest["selection"]
    checks = manifest["checks"]
    failures = Enum.filter(checks, &(&1["status"] in @blocking_statuses))

    check_rows =
      Enum.map_join(checks, "\n", fn check ->
        "| `#{check["id"]}` | #{check["status"]} | #{check["owner"]} | `#{check["suggested_rerun"]}` |"
      end)

    failure_details =
      case failures do
        [] -> "No failures."
        values -> Enum.map_join(values, "\n", &"- `#{&1["id"]}`: #{&1["message"]}")
      end

    """
    # Autonomous PR verification

    - Result: **#{manifest["status"]}**
    - Base: `#{manifest["base"]["ref"]}` (`#{manifest["base"]["sha"]}`)
    - Head: `#{manifest["head"]["sha"]}`
    - Profiles: #{Enum.join(selection["profiles"], ", ")}
    - Risk surfaces: #{Enum.join(selection["risk_surfaces"], ", ")}
    - Scenarios: #{Enum.join(selection["scenarios"], ", ")}
    - Changed files: #{length(selection["changed_files"])}
    - Evidence retention: #{manifest["retention"]["days"]} days (#{manifest["retention"]["class"]})

    ## Checks

    | Check | Status | Owner | Focused rerun |
    |---|---|---|---|
    #{check_rows}

    ## Failure details

    #{failure_details}

    ## Comparison with prior evidence

    - New failures: #{join_or_none(manifest["comparison"]["new_failures"])}
    - Resolved failures: #{join_or_none(manifest["comparison"]["resolved_failures"])}
    - Unchanged failures: #{join_or_none(manifest["comparison"]["unchanged_failures"])}
    """
  end

  @spec commands(map(), Path.t(), String.t()) :: [command_check()]
  def commands(selection, evidence_dir, base_ref) do
    scenario_checks =
      if "scenario" in selection["suites"] do
        Enum.map(selection["scenarios"], fn scenario ->
          command(
            "PRV-SCENARIO-#{code_fragment(scenario)}",
            "platform-accounting",
            "mix",
            [
              "backfill.test_company.verify",
              scenario,
              "--evidence",
              Path.join([evidence_dir, "scenarios", scenario]),
              "--json"
            ]
          )
        end)
      else
        []
      end

    suite_checks =
      Enum.flat_map(@suite_order, fn
        "migration" ->
          optional_command(selection, "migration", fn ->
            command("PRV-MIGRATION-001", "platform-accounting", "mix", [
              "backfill.migration.rehearse",
              "--base",
              base_ref,
              "--evidence",
              Path.join(evidence_dir, "migrations"),
              "--json"
            ])
          end)

        "connector" ->
          optional_command(selection, "connector", fn ->
            command(
              "PRV-CONNECTOR-001",
              "connectors",
              "bash",
              ["connectors/mercury/qualification/check.sh"]
            )
          end)

        "browser" ->
          optional_command(selection, "browser", fn ->
            command(
              "PRV-BROWSER-001",
              "product-engineering",
              "./scripts/run_browser_tests.sh",
              [],
              [{"BACKFILL_BROWSER_EVIDENCE", Path.join(evidence_dir, "browser")}]
            )
          end)

        "scenario" ->
          []
      end)

    scenario_checks ++ suite_checks
  end

  defp merge_selection(default, rules) do
    %{
      "profiles" => collect(default, rules, "profiles"),
      "suites" => collect(default, rules, "suites", @suite_order),
      "scenarios" => collect(default, rules, "scenarios"),
      "risk_surfaces" => collect(default, rules, "risk_surfaces"),
      "owners" =>
        (default["owners"] ++ Enum.map(rules, & &1["owner"]))
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()
        |> Enum.sort()
    }
  end

  defp explicit_selection(profile, default, rules) do
    %{
      "profiles" => [profile],
      "suites" => Map.fetch!(@profile_suites, profile),
      "scenarios" => explicit_scenarios(profile, default, rules),
      "risk_surfaces" => collect(default, rules, "risk_surfaces"),
      "owners" =>
        (default["owners"] ++ Enum.map(rules, & &1["owner"]))
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()
        |> Enum.sort()
    }
  end

  defp explicit_scenarios("fast", default, _rules), do: default["scenarios"]

  defp explicit_scenarios(profile, _default, _rules) when profile in ["deep", "nightly"] do
    ScenarioRegistry.list() |> Enum.map(& &1.id) |> Enum.sort()
  end

  defp explicit_scenarios(_profile, default, rules), do: collect(default, rules, "scenarios")

  defp collect(default, rules, key, order \\ nil) do
    values = (default[key] || []) ++ Enum.flat_map(rules, &(&1[key] || []))
    unique = Enum.uniq(values)
    if order, do: Enum.filter(order, &(&1 in unique)), else: Enum.sort(unique)
  end

  defp matches_rule?(path, rule) do
    path in (rule["exact_paths"] || []) or
      Enum.any?(rule["path_prefixes"] || [], &String.starts_with?(path, &1)) or
      Enum.any?(
        rule["path_contains"] || [],
        &String.contains?(String.downcase(path), String.downcase(&1))
      )
  end

  defp optional_command(selection, suite, build) do
    if suite in selection["suites"], do: [build.()], else: []
  end

  defp command(id, owner, executable, args, env \\ []) do
    pool_size = System.get_env("BACKFILL_VERIFICATION_POOL_SIZE") || "10"

    # ci-beam provides a compiled build for this revision, even on a cache miss.
    args =
      if executable == "mix" and System.get_env("BACKFILL_PR_PRECOMPILED") == "true",
        do: ~w(do app.config --no-compile +) ++ args,
        else: args

    %{
      id: id,
      owner: owner,
      executable: executable,
      args: args,
      env: env |> Map.new() |> Map.put_new("ECTO_POOL_SIZE", pool_size) |> Map.to_list()
    }
  end

  defp run_check(check, runner, evidence_dir, flake_policy) do
    started = System.monotonic_time(:millisecond)

    {output, exit_code} =
      try do
        runner.(check)
      rescue
        exception -> {Exception.format(:error, exception, __STACKTRACE__), 127}
      catch
        kind, reason -> {Exception.format(kind, reason, __STACKTRACE__), 127}
      end

    duration = System.monotonic_time(:millisecond) - started
    log_path = Path.join([evidence_dir, "logs", "#{String.downcase(check.id)}.log"])
    File.write!(log_path, output)
    command_text = Enum.join([check.executable | check.args], " ")
    quarantine = Enum.find(flake_policy["quarantines"], &(&1["check_id"] == check.id))

    status =
      cond do
        exit_code == 0 -> "passed"
        quarantine -> "quarantined"
        true -> "failed"
      end

    %{
      "id" => check.id,
      "status" => status,
      "owner" => check.owner,
      "command" => command_text,
      "suggested_rerun" => command_text,
      "duration_ms" => duration,
      "log" => Path.relative_to(log_path, evidence_dir),
      "message" =>
        cond do
          exit_code == 0 ->
            "completed successfully"

          quarantine ->
            "known quarantined failure exited with status #{exit_code}; still blocking"

          true ->
            "exited with status #{exit_code}"
        end,
      "quarantined" => not is_nil(quarantine),
      "quarantine" => quarantine
    }
  end

  defp coverage_check(selection) do
    omitted_suites = selection["omitted_suites"]
    omitted_scenarios = selection["omitted_scenarios"]
    complete? = omitted_suites == [] and omitted_scenarios == []

    %{
      "id" => "PRV-COVERAGE-001",
      "status" => if(complete?, do: "passed", else: "failed"),
      "owner" => "developer-experience",
      "command" => "validate requested profile against impact-selected suites and scenarios",
      "suggested_rerun" => "mix backfill.pr.verify --profile auto",
      "duration_ms" => 0,
      "log" => "",
      "message" =>
        if complete? do
          "requested profile covers every impact-selected suite and scenario"
        else
          "requested profile omits required suites [#{Enum.join(omitted_suites, ", ")}] " <>
            "or scenarios [#{Enum.join(omitted_scenarios, ", ")}]"
        end,
      "quarantined" => false,
      "quarantine" => nil
    }
  end

  defp flake_policy_check(policy) do
    errors = validate_flake_policy(policy)

    %{
      "id" => "PRV-FLAKE-001",
      "status" => if(errors == [], do: "passed", else: "failed"),
      "owner" => "developer-experience",
      "command" => "validate apps/backfill_core/priv/testing/flake_policy.json",
      "suggested_rerun" => "mix backfill.pr.verify --profile fast",
      "duration_ms" => 0,
      "log" => "",
      "message" =>
        if(errors == [],
          do: "no rerun-to-green policy and all quarantines are owned",
          else: Enum.join(errors, "; ")
        ),
      "quarantined" => false,
      "quarantine" => nil
    }
  end

  @spec validate_flake_policy(map(), Date.t()) :: [String.t()]
  def validate_flake_policy(policy, today \\ Date.utc_today()) do
    rerun_errors =
      if policy["reruns_allowed"] == 0,
        do: [],
        else: ["reruns_allowed must remain zero"]

    quarantine_errors =
      Enum.flat_map(policy["quarantines"] || [], fn quarantine ->
        required = ~w(check_id owner expires reason)
        missing = Enum.reject(required, &is_binary(quarantine[&1]))

        Enum.map(missing, &"quarantine missing #{&1}") ++
          quarantine_expiry_errors(quarantine, today)
      end)

    rerun_errors ++ quarantine_errors
  end

  defp quarantine_expiry_errors(quarantine, today) do
    case Date.from_iso8601(quarantine["expires"] || "") do
      {:ok, expiry} -> expired_quarantine_errors(quarantine["check_id"], expiry, today)
      {:error, _reason} -> ["#{quarantine["check_id"] || "unknown"} has invalid expiry"]
    end
  end

  defp expired_quarantine_errors(check_id, expiry, today) do
    if Date.before?(expiry, today), do: ["#{check_id} quarantine expired"], else: []
  end

  defp compare(checks, nil) do
    failed = failed_ids(checks)

    %{
      "source" => nil,
      "new_failures" => failed,
      "resolved_failures" => [],
      "unchanged_failures" => []
    }
  end

  defp compare(checks, previous_path) do
    previous = read_json!(previous_path)
    current_failures = MapSet.new(failed_ids(checks))
    previous_failures = MapSet.new(failed_ids(previous["checks"] || []))

    %{
      "source" => previous_path,
      "new_failures" =>
        current_failures
        |> MapSet.difference(previous_failures)
        |> MapSet.to_list()
        |> Enum.sort(),
      "resolved_failures" =>
        previous_failures
        |> MapSet.difference(current_failures)
        |> MapSet.to_list()
        |> Enum.sort(),
      "unchanged_failures" =>
        current_failures
        |> MapSet.intersection(previous_failures)
        |> MapSet.to_list()
        |> Enum.sort()
    }
  end

  defp failed_ids(checks) do
    checks
    |> Enum.filter(&(&1["status"] in @blocking_statuses))
    |> Enum.map(& &1["id"])
    |> Enum.sort()
  end

  defp write_evidence!(manifest, evidence_dir) do
    schema = Application.app_dir(:backfill_core, "priv/testing/pr_verification.schema.json")

    case JsonSchema.validate(manifest, schema) do
      :ok -> :ok
      {:error, errors} -> raise ArgumentError, "invalid PR evidence: #{inspect(errors)}"
    end

    summary = markdown(manifest)

    File.write!(
      Path.join(evidence_dir, "manifest.json"),
      Jason.encode!(manifest, pretty: true) <> "\n"
    )

    File.write!(Path.join(evidence_dir, "summary.md"), summary)

    File.write!(
      Path.join(evidence_dir, "semantic-diff.json"),
      Jason.encode!(manifest["comparison"], pretty: true) <> "\n"
    )

    if github_summary = System.get_env("GITHUB_STEP_SUMMARY") do
      File.write!(github_summary, summary <> "\n", [:append])
    end
  end

  defp default_command_runner(check, root) do
    executable =
      if String.contains?(check.executable, "/"),
        do: Path.expand(check.executable, root),
        else: check.executable

    System.cmd(executable, check.args,
      cd: root,
      env: check.env,
      stderr_to_stdout: true
    )
  end

  defp default_git_runner(args, root) do
    System.cmd("git", args, cd: root, stderr_to_stdout: true)
  end

  defp git_value!(runner, args) do
    case runner.(args) do
      {output, 0} ->
        String.trim(output)

      {output, status} ->
        raise "git #{Enum.join(args, " ")} failed (#{status}): #{String.trim(output)}"
    end
  end

  defp load_flake_policy! do
    :backfill_core
    |> Application.app_dir("priv/testing/flake_policy.json")
    |> read_json!()
  end

  defp read_json!(path), do: path |> File.read!() |> Jason.decode!()

  defp code_fragment(value) do
    value
    |> String.upcase()
    |> String.replace(~r/[^A-Z0-9]+/, "-")
  end

  defp join_or_none([]), do: "none"
  defp join_or_none(values), do: Enum.join(values, ", ")
end
