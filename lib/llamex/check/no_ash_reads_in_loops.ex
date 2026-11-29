defmodule Llamex.Check.NoAshReadsInLoops do
  @moduledoc """
  Flags Ash reads inside the function of an `Enum`/`Stream` iteration or a
  `for` comprehension body.
  """

  use Credo.Check,
    base_priority: :high,
    category: :warning,
    param_defaults: [skip_tests: true],
    explanations: [
      check: """
      An Ash read (`Ash.get!/2`, `Ash.read!/1`, `Ash.load!/2`, `Ash.count!/1`,
      `Ash.exists?/1`, ...) inside the function passed to `Enum.map/2`,
      `Enum.each/2` and friends, or inside a `for` body, runs one query per
      element: the N+1 query problem. It is fast on a small test fixture and
      slow on production data.

      Fetch everything in one query before the loop instead: filter on all
      the ids at once (`id in ^ids`), filter through a relationship
      (`exists(rel, ...)`), or `Ash.Query.load/2` the related records on the
      outer query.

      Writes (`Ash.create!/2`, `Ash.update!/2`, ...) are not flagged: one
      write per element is often intended. Use a bulk action when it is not.
      """,
      params: [
        skip_tests:
          "When true, files under `test/`, `*_test.exs` files, and files under `lib/mix/tasks/` are skipped."
      ]
    ]

  alias Credo.IssueMeta
  alias Llamex.Analysis.{AST, Source}

  @read_functions [
    :get,
    :get!,
    :read,
    :read!,
    :read_one,
    :read_one!,
    :load,
    :load!,
    :count,
    :count!,
    :exists,
    :exists?,
    :aggregate,
    :aggregate!
  ]

  @iteration_functions %{
    Enum => [
      :all?,
      :any?,
      :count,
      :each,
      :filter,
      :find,
      :find_value,
      :flat_map,
      :flat_map_reduce,
      :group_by,
      :into,
      :map,
      :map_join,
      :map_reduce,
      :reduce,
      :reduce_while,
      :reject,
      :sort_by,
      :split_with,
      :sum_by,
      :uniq_by,
      :zip_with
    ],
    Stream => [:each, :filter, :flat_map, :map, :reject, :transform, :uniq_by, :zip_with],
    Map => [:new],
    MapSet => [:new]
  }

  @impl true
  def run(source_file, params \\ []) do
    if Source.skip_tests?(source_file, params, __MODULE__) do
      []
    else
      ast = AST.ast(source_file)
      issue_meta = IssueMeta.for(source_file, params)

      ast
      |> AST.walk_with_ancestors(&read_in_loop_issue(&1, &2, issue_meta))
      |> Enum.uniq_by(&{&1.line_no, &1.trigger})
    end
  end

  defp read_in_loop_issue(node, ancestors, issue_meta) do
    with %{module_name: "Ash", function: function} = call when function in @read_functions <-
           AST.call_identity(node),
         loop when not is_nil(loop) <- enclosing_loop(node, ancestors) do
      format_issue(issue_meta,
        message:
          "#{call.trigger} inside #{loop} runs one query per element. Fetch the records in one query before the loop",
        trigger: call.trigger,
        line_no: call.line
      )
    else
      _ -> nil
    end
  end

  # The nearest iteration the node runs inside: a function literal or
  # capture passed to an iteration call, or the `do` body of a `for`.
  defp enclosing_loop(node, ancestors) do
    [node | ancestors]
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.find_value(fn
      [{kind, _, _} = function, parent] when kind in [:fn, :&] -> iteration_name(parent, function)
      [_child, {:for, _, args}] -> for_body_name(args, node)
      _ -> nil
    end)
  end

  defp iteration_name(parent, function) do
    case AST.call_identity(parent) do
      %{module: module, function: name, args: args, trigger: trigger} ->
        if name in Map.get(@iteration_functions, module, []) and function in args, do: trigger

      nil ->
        nil
    end
  end

  defp for_body_name(args, node) do
    body = args |> List.last() |> keyword_do()
    if body && contains?(body, node), do: "a for comprehension"
  end

  defp keyword_do(keyword) when is_list(keyword), do: Keyword.get(keyword, :do)
  defp keyword_do(_), do: nil

  defp contains?(ast, node) do
    {_ast, found?} =
      Macro.prewalk(ast, false, fn current, found? -> {current, found? or current == node} end)

    found?
  end
end
