# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Elixir Team

defmodule Module.Checker do
  @moduledoc false

  def check_locals(definitions, used_private, env) do
    {public, private} =
      definitions
      |> Enum.sort()
      |> Enum.split_with(fn {_, kind, _, _} -> kind in [:def, :defmacro] end)

    definitions = Map.new(definitions, fn {fa, _, _, _} = def -> {fa, def} end)

    reachable = Enum.reduce(public, %{}, &visit(&1, &2, definitions, env))

    used =
      Enum.reduce(used_private, reachable, fn fa, seen ->
        visit(Map.fetch!(definitions, fa), seen, definitions, env)
      end)

    {unreachable, _seen} =
      Enum.reduce(Enum.reverse(private), {[], used}, fn {fa, kind, meta, _} = def,
                                                        {unreachable, seen} ->
        warn_unused(fa, kind, meta, used, env)
        seen = visit(def, seen, definitions, env)
        roots = if kind == :defp, do: used, else: reachable
        {if(is_map_key(roots, fa), do: unreachable, else: [fa | unreachable]), seen}
      end)

    unreachable
  end

  defp visit({fa, _, _, clauses}, seen, definitions, env) when not is_map_key(seen, fa) do
    walk_clauses(clauses, env.file, Map.put(seen, fa, true), fn
      {:local, callee}, meta, file, seen ->
        case definitions do
          %{^callee => {_, kind, _, _} = def} ->
            if kind in [:defmacro, :defmacrop] and not Keyword.has_key?(meta, :super) do
              local_error(:incorrect_dispatch, callee, meta, %{env | file: file, function: fa})
            end

            visit(def, seen, definitions, env)

          %{} ->
            local_error(:undefined_function, callee, meta, %{env | file: file, function: fa})
            seen
        end

      _, _, _, seen ->
        seen
    end)
  end

  defp visit(_, seen, _, _), do: seen

  defp local_error(reason, {name, _} = fa, meta, env) do
    meta = :elixir_env.calculate_span(meta, name)
    :elixir_errors.module_error(meta, env, __MODULE__, {reason, fa, env.module})
  end

  defp warn_unused({name, arity} = fa, kind, meta, used, env) do
    min = arity - Keyword.get(meta, :defaults, 0)

    unless meta[:context] != nil or meta[:from_super] == true do
      case Enum.find(min..arity, &is_map_key(used, {name, &1})) do
        nil -> :elixir_errors.file_warn(meta, env, __MODULE__, {:unused_def, fa, kind})
        ^min -> :ok
        count -> :elixir_errors.file_warn(meta, env, __MODULE__, {:unused_args, fa, count})
      end
    end
  end

  def warnings(module, file, definitions, no_warn_undefined, cache) do
    Enum.reduce(definitions, [], fn {{name, arity}, _, _, clauses}, warnings ->
      walk_clauses(clauses, file, warnings, fn event, meta, file, warnings ->
        if meta[:generated] do
          warnings
        else
          location = {file, meta, {module, name, arity}}
          check_event(event, location, no_warn_undefined, cache, warnings)
        end
      end)
    end)
  end

  defp check_event({:remote, module, fun, arity}, location, exclusions, cache, warnings) do
    check_export(module, fun, arity, location, exclusions, cache, warnings)
  end

  defp check_event({:struct, module, kind, pairs}, location, exclusions, cache, warnings) do
    with true <- Code.ensure_loaded?(module) and function_exported?(module, :__info__, 1),
         info when is_list(info) <- module.__info__(:struct) do
      warnings = check_export(module, :__struct__, 0, location, exclusions, cache, warnings)

      Enum.reduce(pairs, warnings, fn {key, _}, warnings ->
        if Enum.any?(info, &(&1.field == key)) do
          warnings
        else
          [{__MODULE__, {:unknown_struct_field, kind, module, key}, location} | warnings]
        end
      end)
    else
      _ -> [{__MODULE__, {:unknown_struct, kind, module}, location} | warnings]
    end
  end

  defp check_event({:local, _}, _, _, _, warnings), do: warnings

  defp check_export(_module, :module_info, arity, _, _, _, warnings) when arity in [0, 1],
    do: warnings

  defp check_export(:erlang, fun, 2, _, _, _, warnings) when fun in [:andalso, :orelse],
    do: warnings

  defp check_export(module, fun, arity, {_, meta, _} = location, exclusions, cache, warnings) do
    result =
      unless meta[:runtime_module] do
        case Module.ParallelChecker.fetch_export(cache, module, fun, arity) do
          {:ok, :erlang, _} ->
            case :otp_internal.obsolete(module, fun, arity) do
              {:deprecated, text} when is_list(text) ->
                {:deprecated, :string.titlecase(List.to_string(text))}

              {:deprecated, text, removal} when is_list(text) and is_list(removal) ->
                text = :string.titlecase(List.to_string(text))
                {:deprecated, ["It will be removed in ", List.to_string(removal), ". ", text]}

              _ ->
                nil
            end

          {:ok, _, reason} ->
            reason && {:deprecated, reason}

          {:badfunction, mode} when mode != :erlang and fun == :__info__ and arity == 1 ->
            nil

          error ->
            if exclusions != :all and module not in exclusions and
                 {module, fun, arity} not in exclusions do
              {:undefined, error}
            end
        end
      end

    case result do
      {kind, detail} -> [{__MODULE__, {kind, detail, module, fun, arity}, location} | warnings]
      nil -> warnings
    end
  end

  defp walk_clauses(clauses, file, acc, check) do
    Enum.reduce(clauses, acc, fn {meta, args, guards, body}, acc ->
      file =
        case meta[:file] do
          {file, _} -> file
          nil -> file
        end

      acc = walk(args, :pattern, file, acc, check)
      acc = walk(guards, :guard, file, acc, check)
      walk(body, :expr, file, acc, check)
    end)
  end

  defp walk([head | tail], kind, file, acc, check) do
    walk(tail, kind, file, walk(head, kind, file, acc, check), check)
  end

  defp walk({left, right}, kind, file, acc, check) do
    walk(right, kind, file, walk(left, kind, file, acc, check), check)
  end

  defp walk({{:., _, [module, name]}, meta, args}, _, file, acc, check) when is_atom(module) do
    acc = check.({:remote, module, name, length(args)}, meta, file, acc)
    walk(args, :expr, file, acc, check)
  end

  defp walk({{:., _, receiver}, _, args}, _, file, acc, check) do
    walk(args, :expr, file, walk(receiver, :expr, file, acc, check), check)
  end

  defp walk({:&, _, [{:/, _, [{{:., _, [module, name]}, meta, []}, arity]}]}, _, file, acc, check) do
    if is_atom(module) do
      check.({:remote, module, name, arity}, meta, file, acc)
    else
      walk(module, :expr, file, acc, check)
    end
  end

  defp walk({:&, _, [{:/, _, [{name, meta, _}, arity]}]}, _, file, acc, check) do
    check.({:local, {name, arity}}, meta, file, acc)
  end

  defp walk({:%, meta, [module, {:%{}, _, pairs}]}, kind, file, acc, check) do
    acc =
      case {module, kind, pairs} do
        {module, :expr, [{:|, _, [_, updates]}]} when is_atom(module) ->
          check.({:struct, module, :update, updates}, meta, file, acc)

        {module, kind, _} when is_atom(module) and kind in [:expr, :guard] ->
          check.({:struct, module, :build, []}, meta, file, acc)

        {module, :pattern, _} when is_atom(module) ->
          check.({:struct, module, :pattern, pairs}, meta, file, acc)

        _ ->
          acc
      end

    walk(pairs, kind, file, acc, check)
  end

  defp walk({:=, _, [left, right]}, kind, file, acc, check) do
    walk(right, kind, file, walk(left, :pattern, file, acc, check), check)
  end

  defp walk({:when, _, args}, :pattern, file, acc, check) when is_list(args) do
    {guard, patterns} = List.pop_at(args, -1)
    walk(guard, :guard, file, walk(patterns, :pattern, file, acc, check), check)
  end

  defp walk({:when, _, guards}, :guard, file, acc, check) when is_list(guards) do
    walk(guards, :guard, file, acc, check)
  end

  defp walk({op, _, args}, _, file, acc, check) when op in [:for, :with] and is_list(args) do
    Enum.reduce(args, acc, fn
      {:<-, _, [left, right]}, acc ->
        walk(right, :expr, file, walk(left, :pattern, file, acc, check), check)

      {:<<>>, _, [{:<-, _, [left, right]}]}, acc when op == :for ->
        walk(right, :expr, file, walk(left, :pattern, file, acc, check), check)

      expr, acc ->
        walk(expr, :expr, file, acc, check)
    end)
  end

  defp walk({:"::", _, [value, specifier]}, kind, file, acc, check) do
    walk_size(specifier, file, walk(value, kind, file, acc, check), check)
  end

  defp walk({:cond, _, [[do: clauses]]}, _, file, acc, check) do
    walk(clauses, :cond, file, acc, check)
  end

  defp walk({:receive, _, [blocks]}, _, file, acc, check) do
    acc = walk(blocks[:do], :expr, file, acc, check)
    walk(blocks[:after], :cond, file, acc, check)
  end

  defp walk({:try, _, [blocks]}, _, file, acc, check) do
    Enum.reduce(blocks, acc, fn
      {:rescue, clauses}, acc -> walk(clauses, :rescue, file, acc, check)
      {_, block}, acc -> walk(block, :expr, file, acc, check)
    end)
  end

  defp walk({:->, _, [[{:in, meta, [_var, modules]}], body]}, :rescue, file, acc, check) do
    acc = Enum.reduce(modules, acc, &check.({:struct, &1, :rescue, []}, meta, file, &2))
    walk(body, :expr, file, acc, check)
  end

  defp walk({:->, _, [head, body]}, kind, file, acc, check) do
    kind = if kind == :cond, do: :expr, else: :pattern
    walk(body, :expr, file, walk(head, kind, file, acc, check), check)
  end

  defp walk({:super, meta, args}, _, file, acc, check) when is_list(args) do
    {_, name} = Keyword.fetch!(meta, :super)
    acc = check.({:local, {name, length(args)}}, meta, file, acc)
    walk(args, :expr, file, acc, check)
  end

  defp walk({name, meta, args}, kind, file, acc, check) when is_atom(name) and is_list(args) do
    arity = length(args)

    acc =
      if kind == :expr and not :elixir_import.special_form(name, arity) do
        check.({:local, {name, arity}}, meta, file, acc)
      else
        acc
      end

    walk(args, kind, file, acc, check)
  end

  defp walk(_, _, _, acc, _), do: acc

  defp walk_size({:-, _, [left, right]}, file, acc, check) do
    walk_size(right, file, walk_size(left, file, acc, check), check)
  end

  defp walk_size({:size, _, [size]}, file, acc, check), do: walk(size, :expr, file, acc, check)
  defp walk_size(_, _, acc, _), do: acc

  def format_diagnostic({:undefined, :badmodule, module, fun, arity}) do
    diagnostic([
      Exception.format_mfa(module, fun, arity),
      " is undefined (module ",
      inspect(module),
      " is not available or is yet to be defined)",
      UndefinedFunctionError.hint_for_missing_module(module, fun, arity)
    ])
  end

  def format_diagnostic({:undefined, {:badfunction, _}, module, fun, arity}) do
    _ = Code.ensure_loaded(module)

    diagnostic([
      Exception.format_mfa(module, fun, arity),
      " is undefined or private",
      UndefinedFunctionError.hint_for_loaded_module(module, fun, arity)
    ])
  end

  def format_diagnostic({:deprecated, reason, module, fun, arity}) do
    diagnostic([Exception.format_mfa(module, fun, arity), " is deprecated. ", reason])
  end

  def format_diagnostic({:unknown_struct, kind, module}) do
    detail =
      case {Code.ensure_loaded?(module), kind} do
        {true, :build} -> "the module may have been redefined as it no longer defines a struct"
        {false, :build} -> "the module may have been removed during compilation"
        {true, _} -> "there is such module but it does not define a struct"
        {false, _} -> "module #{inspect(module)} is not available or is yet to be defined"
      end

    diagnostic("struct #{inspect(module)} is undefined (#{detail})", kind)
  end

  def format_diagnostic({:unknown_struct_field, kind, module, field}) do
    diagnostic("unknown key #{inspect(field)} for struct #{inspect(module)}", kind)
  end

  defp diagnostic(message, kind \\ :call) do
    severity = if kind in [:pattern, :build], do: :error, else: :warning
    %{message: IO.iodata_to_binary(message), group: true, severity: severity}
  end

  def format_error({:unused_args, {name, arity}, arity}),
    do:
      "default values for the optional arguments in the private function #{name}/#{arity} are never used"

  def format_error({:unused_args, {name, arity}, count}) when arity - count == 1,
    do:
      "the default value for the last optional argument in the private function #{name}/#{arity} is never used"

  def format_error({:unused_args, {name, arity}, count}),
    do:
      "the default values for the last #{arity - count} optional arguments in the private function #{name}/#{arity} are never used"

  def format_error({:unused_def, {name, arity}, :defp}), do: "function #{name}/#{arity} is unused"

  def format_error({:unused_def, {name, arity}, :defmacrop}),
    do: "macro #{name}/#{arity} is unused"

  def format_error({:undefined_function, {f, a}, _})
      when {f, a} in [__info__: 1, behaviour_info: 1, module_info: 1, module_info: 0],
      do:
        "undefined function #{f}/#{a} (this function is auto-generated by the compiler and must always be called as a remote, as in __MODULE__.#{f}/#{a})"

  def format_error({:undefined_function, {f, a}, module}),
    do:
      "undefined function #{f}/#{a} (expected #{inspect(module)} to define such a function or for it to be imported, but none are available)"

  def format_error({:incorrect_dispatch, {f, a}, _module}),
    do: "cannot invoke macro #{f}/#{a} before its definition"
end
