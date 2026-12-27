# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Elixir Team
# SPDX-FileCopyrightText: 2012 Plataformatec

defmodule IEx.History do
  @moduledoc false

  alias IEx.History

  defstruct queue: :queue.new(), size: 0, start: 1

  @doc """
  Initializes IEx history state.
  """
  def init(start), do: %History{start: start}

  @doc """
  Appends one entry to the history.
  """
  def append(%History{} = state, entry, limit) do
    {collect?, state} =
      state
      |> append(entry)
      |> prune(limit)

    if collect?, do: collect_garbage()
    state
  end

  @doc """
  Enumerates over all items in the history starting from the oldest one and
  applies `fun` to each one in turn.
  """
  def each(%History{queue: q}, fun) do
    :lists.foreach(fun, :queue.to_list(q))
  end

  @doc """
  Gets the nth item from the history.

  If `n` < 0, the count starts from the most recent item and goes back in time.
  """
  def nth(%History{queue: q, size: size, start: start}, n)
      when n - start >= 0 and n - start < size do
    :lists.nth(n - start + 1, :queue.to_list(q))
  end

  def nth(%History{queue: q, size: size}, n)
      when n < 0 and size + n >= 0 do
    :lists.nth(size + n + 1, :queue.to_list(q))
  end

  def nth(%History{size: 0}, n) do
    raise "v(#{n}) is out of bounds, no entries were stored in history so far"
  end

  def nth(%History{size: size, start: start}, n) do
    raise "v(#{n}) is out of bounds, the currently preserved history ranges from #{start} to #{start + size - 1} " <>
            "(or use negative numbers to look from the end)"
  end

  defp append(%{queue: q, size: size} = state, item) do
    %{state | queue: :queue.in(item, q), size: size + 1}
  end

  # Based on https://github.com/erlang/otp/blob/7dcccee4371477e983f026db9e243cb66900b1ef/lib/stdlib/src/shell.erl#L1401
  defp collect_garbage() do
    collect_proc_garbage(Process.whereis(:user))
    collect_proc_garbage(Process.group_leader())
    :erlang.garbage_collect()
  end

  defp collect_proc_garbage(process) do
    try do
      :erlang.garbage_collect(process)
    catch
      _, _ -> nil
    end
  end

  defp prune(state, limit) when limit < 0 do
    {false, state}
  end

  defp prune(%{start: start, queue: q, size: size} = state, limit) do
    {collect?, q, size, start} = prune(q, size, start, limit, false)
    {collect?, %{state | queue: q, size: size, start: start}}
  end

  defp prune(q, size, counter, limit, collect?) when size <= limit do
    {collect?, q, size, counter}
  end

  defp prune(q, size, counter, limit, collect?) do
    {{:value, entry}, q} = :queue.out(q)
    collect? = collect? || has_binary(entry)
    prune(q, size - 1, counter + 1, limit, collect?)
  end

  # Checks val and each of its elements (if it is a list or a tuple)
  # recursively to see if it has any large binaries (outside of the heap).
  defp has_binary(val) when is_tuple(val), do: has_binary(Tuple.to_list(val))
  defp has_binary([head | tail]), do: has_binary(head) or has_binary(tail)
  defp has_binary(val) when byte_size(val) > 64, do: true
  defp has_binary(_), do: false
end
