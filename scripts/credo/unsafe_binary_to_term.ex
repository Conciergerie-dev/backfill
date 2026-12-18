# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Credo.Check.Warning.UnsafeBinaryToTerm do
  @moduledoc false

  use Credo.Check,
    base_priority: :high,
    category: :warning,
    explanations: [
      check: """
      Deserializing External Term Format binaries with `:erlang.binary_to_term/1,2`
      or `Plug.Crypto.non_executable_binary_to_term/1,2` is forbidden in this repository.

      Use an explicit, non-ETF serialization format such as JSON (`JSON.decode/1` or
      `Jason.decode/1`) instead.
      """
    ]

  @empty_scope %{aliases: %{}, imported_arities: MapSet.new()}
  @all_arities MapSet.new([1, 2])
  @def_kinds [:def, :defp, :defmacro, :defmacrop]

  @doc false
  @impl true
  def run(%SourceFile{} = source_file, params) do
    ctx = Context.build(source_file, params, __MODULE__)
    {ctx, _scope} = Credo.Code.prewalk(source_file, &walk/2, {ctx, @empty_scope})
    ctx.issues
  end

  defp walk({:defmodule, _meta, args}, {ctx, scope}) do
    {ctx, _inner_scope} = Credo.Code.prewalk(args, &walk/2, {ctx, @empty_scope})
    {nil, {ctx, scope}}
  end

  defp walk({def_kind, _meta, [head | rest]}, {ctx, scope}) when def_kind in @def_kinds do
    {ctx, _inner_scope} =
      Credo.Code.prewalk([def_head_children(head), rest], &walk/2, {ctx, scope})

    {nil, {ctx, scope}}
  end

  defp walk({:alias, _meta, args} = ast, {ctx, scope}) do
    {ast, {ctx, %{scope | aliases: update_aliases(args, scope.aliases)}}}
  end

  defp walk({:import, _meta, args} = ast, {ctx, scope}) do
    arities =
      MapSet.union(scope.imported_arities, imported_non_executable_arities(args, scope.aliases))

    {ast, {ctx, %{scope | imported_arities: arities}}}
  end

  defp walk({:&, _meta, [{:/, _, [target, arity]}]}, {ctx, scope}) when arity in [1, 2] do
    case forbidden_capture(target, arity, scope) do
      {call_label, trigger, meta} ->
        {nil, {put_issue(ctx, issue_for(ctx, meta, call_label, trigger)), scope}}

      nil ->
        {[target], {ctx, scope}}
    end
  end

  defp walk({:|>, _pipe_meta, [lhs, rhs]}, {ctx, scope}) do
    case forbidden_pipe_rhs(rhs, scope) do
      {call_label, trigger, meta, args} ->
        {[lhs, args], {put_issue(ctx, issue_for(ctx, meta, call_label, trigger)), scope}}

      nil ->
        {[lhs, pipe_rhs_args(rhs)], {ctx, scope}}
    end
  end

  defp walk({:apply, meta, [mod_ast, fun_ast, _args_ast] = args} = ast, {ctx, scope}) do
    case forbidden_apply(mod_ast, fun_ast, scope.aliases) do
      {:ok, call_label} ->
        {args, {put_issue(ctx, issue_for(ctx, meta, call_label, "apply")), scope}}

      :error ->
        {ast, {ctx, scope}}
    end
  end

  defp walk(
         {{:., _dot_meta, [{:__aliases__, _, kernel_parts}, :apply]}, meta,
          [mod_ast, fun_ast, _args_ast] = args} = ast,
         {ctx, scope}
       )
       when kernel_parts in [[:Kernel], [:"Elixir", :Kernel]] do
    case forbidden_apply(mod_ast, fun_ast, scope.aliases) do
      {:ok, call_label} ->
        {args, {put_issue(ctx, issue_for(ctx, meta, call_label, "Kernel.apply")), scope}}

      :error ->
        {ast, {ctx, scope}}
    end
  end

  defp walk({{:., _dot_meta, call}, meta, args} = ast, {ctx, scope}) when is_list(args) do
    case forbidden_call(call, length(args), scope.aliases) do
      {call_label, trigger} ->
        {args, {put_issue(ctx, issue_for(ctx, meta, call_label, trigger)), scope}}

      nil ->
        {ast, {ctx, scope}}
    end
  end

  defp walk({:non_executable_binary_to_term, meta, args} = ast, {ctx, scope})
       when is_list(args) and length(args) in [1, 2] do
    arity = length(args)

    if MapSet.member?(scope.imported_arities, arity) do
      call_label = "Plug.Crypto.non_executable_binary_to_term/#{arity}"

      {args,
       {put_issue(ctx, issue_for(ctx, meta, call_label, "non_executable_binary_to_term")), scope}}
    else
      {ast, {ctx, scope}}
    end
  end

  defp walk(ast, acc), do: {ast, acc}

  defp def_head_children({:when, _, [call, guard]}), do: [def_head_children(call), guard]
  defp def_head_children({_name, _, args}) when is_list(args), do: args
  defp def_head_children(_other), do: []

  defp pipe_rhs_args({{:., _, dot_args}, _, args}) when is_list(args), do: [dot_args, args]
  defp pipe_rhs_args({fun, _, args}) when is_atom(fun) and is_list(args), do: args
  defp pipe_rhs_args(other), do: other

  defp forbidden_capture({{:., _, call}, meta, []}, arity, scope) do
    case forbidden_call(call, arity, scope.aliases) do
      {call_label, trigger} -> {call_label, trigger, meta}
      nil -> nil
    end
  end

  defp forbidden_capture({:non_executable_binary_to_term, meta, nil}, arity, scope) do
    if MapSet.member?(scope.imported_arities, arity) do
      {"Plug.Crypto.non_executable_binary_to_term/#{arity}", "non_executable_binary_to_term",
       meta}
    end
  end

  defp forbidden_capture(_target, _arity, _scope), do: nil

  defp forbidden_pipe_rhs({{:., _, call}, meta, args}, scope) when is_list(args) do
    case forbidden_call(call, length(args) + 1, scope.aliases) do
      {call_label, trigger} -> {call_label, trigger, meta, args}
      nil -> nil
    end
  end

  defp forbidden_pipe_rhs({:non_executable_binary_to_term, meta, args}, scope)
       when is_list(args) and length(args) in [0, 1] do
    arity = length(args) + 1

    if MapSet.member?(scope.imported_arities, arity) do
      {"Plug.Crypto.non_executable_binary_to_term/#{arity}", "non_executable_binary_to_term",
       meta, args}
    end
  end

  defp forbidden_pipe_rhs(_rhs, _scope), do: nil

  defp update_aliases([{:__aliases__, _, _parts} = alias_ast], aliases) do
    update_aliases([alias_ast, []], aliases)
  end

  defp update_aliases([{:__aliases__, _, parts}, opts], aliases) when is_list(opts) do
    target = normalize_alias_parts(parts)

    key =
      case Keyword.get(opts, :as) do
        {:__aliases__, _, as_parts} -> normalize_alias_parts(as_parts)
        _ -> [List.last(target)]
      end

    set_alias(aliases, key, target)
  end

  defp update_aliases(
         [{{:., _, [{:__aliases__, _, prefix}, :{}]}, _, sub_aliases}],
         aliases
       )
       when is_list(sub_aliases) do
    update_multi_aliases(prefix, sub_aliases, aliases)
  end

  defp update_aliases(
         [{{:., _, [{:__aliases__, _, prefix}, :{}]}, _, sub_aliases}, opts],
         aliases
       )
       when is_list(sub_aliases) and is_list(opts) do
    update_multi_aliases(prefix, sub_aliases, aliases)
  end

  defp update_aliases(_args, aliases), do: aliases

  defp update_multi_aliases(prefix, sub_aliases, aliases) do
    base = normalize_alias_parts(prefix)

    Enum.reduce(sub_aliases, aliases, fn
      {:__aliases__, _, sub_parts}, acc ->
        target = base ++ sub_parts
        set_alias(acc, [List.last(target)], target)

      _, acc ->
        acc
    end)
  end

  defp set_alias(aliases, key, target) when target in [[:Plug], [:Plug, :Crypto]] do
    Map.put(aliases, key, target)
  end

  defp set_alias(aliases, key, _target), do: Map.delete(aliases, key)

  defp imported_non_executable_arities([mod_ast], aliases) do
    if plug_crypto_ast?(mod_ast, aliases), do: @all_arities, else: MapSet.new()
  end

  defp imported_non_executable_arities([mod_ast, opts], aliases) when is_list(opts) do
    if plug_crypto_ast?(mod_ast, aliases) do
      arities_from_import_opts(opts)
    else
      MapSet.new()
    end
  end

  defp imported_non_executable_arities(_args, _aliases), do: MapSet.new()

  defp arities_from_import_opts(opts) do
    case Keyword.fetch(opts, :only) do
      {:ok, only} when is_list(only) ->
        for {:non_executable_binary_to_term, arity} when arity in [1, 2] <- only,
            into: MapSet.new(),
            do: arity

      {:ok, :functions} ->
        @all_arities

      {:ok, _} ->
        MapSet.new()

      :error ->
        excluded =
          for {:non_executable_binary_to_term, arity} when arity in [1, 2] <-
                List.wrap(Keyword.get(opts, :except, [])),
              into: MapSet.new(),
              do: arity

        MapSet.difference(@all_arities, excluded)
    end
  end

  defp forbidden_apply(:erlang, :binary_to_term, _aliases),
    do: {:ok, ":erlang.binary_to_term/1,2"}

  defp forbidden_apply(mod_ast, :non_executable_binary_to_term, aliases) do
    if plug_crypto_ast?(mod_ast, aliases) do
      {:ok, "Plug.Crypto.non_executable_binary_to_term/1,2"}
    else
      :error
    end
  end

  defp forbidden_apply(_mod_ast, _fun_ast, _aliases), do: :error

  defp forbidden_call([:erlang, :binary_to_term], arity, _aliases) when arity in [1, 2] do
    {":erlang.binary_to_term/#{arity}", ":erlang.binary_to_term"}
  end

  defp forbidden_call([Plug.Crypto, :non_executable_binary_to_term], arity, _aliases)
       when arity in [1, 2] do
    {"Plug.Crypto.non_executable_binary_to_term/#{arity}", "non_executable_binary_to_term"}
  end

  defp forbidden_call([{:__aliases__, _, parts}, :non_executable_binary_to_term], arity, aliases)
       when arity in [1, 2] do
    if plug_crypto_parts?(parts, aliases) do
      module_name = Enum.map_join(parts, ".", &Atom.to_string/1)

      {"Plug.Crypto.non_executable_binary_to_term/#{arity}",
       "#{module_name}.non_executable_binary_to_term"}
    end
  end

  defp forbidden_call(_call, _arity, _aliases), do: nil

  defp plug_crypto_ast?(Plug.Crypto, _aliases), do: true
  defp plug_crypto_ast?({:__aliases__, _, parts}, aliases), do: plug_crypto_parts?(parts, aliases)
  defp plug_crypto_ast?(_ast, _aliases), do: false

  defp plug_crypto_parts?(parts, aliases) do
    normalized = normalize_alias_parts(parts)
    resolved = resolve_alias(normalized, aliases)
    resolved == [:Plug, :Crypto]
  end

  defp resolve_alias(parts, aliases) do
    case Map.fetch(aliases, parts) do
      {:ok, target} -> target
      :error -> resolve_head_alias(parts, aliases)
    end
  end

  defp resolve_head_alias([head | tail] = parts, aliases) do
    case Map.fetch(aliases, [head]) do
      {:ok, target} -> target ++ tail
      :error -> parts
    end
  end

  defp resolve_head_alias(parts, _aliases), do: parts

  defp normalize_alias_parts([:"Elixir" | rest]), do: rest
  defp normalize_alias_parts(parts), do: parts

  defp issue_for(ctx, meta, call_label, trigger) do
    format_issue(ctx,
      message: "Avoid #{call_label}; use JSON instead of External Term Format deserialization.",
      trigger: trigger,
      line_no: meta[:line]
    )
  end
end
