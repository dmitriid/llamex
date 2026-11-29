defmodule Llamex.Check.NoAshReadForFilterValues do
  @moduledoc """
  Flags values read from Ash only to be pinned into the filter of another
  Ash query.
  """

  use Credo.Check,
    base_priority: :normal,
    category: :warning,
    param_defaults: [skip_tests: true],
    explanations: [
      check: """
      Reading records, mapping them to a list of ids (or other values), and
      then pinning that list into the filter of a second query
      (`Ash.Query.filter(court_id in ^court_ids)`) makes two round trips and
      ships every value back and forth, and the list grows with the data.

      The database can do it in one query. Filter through the relationship
      instead (`court.round.event_id in ^event_ids`), or use `exists/2`
      (`not exists(challenges, status == :issued)`) when the condition is
      about related records.

      The check follows the value through variables and through local
      helper functions that return it.
      """,
      params: [
        skip_tests:
          "When true, files under `test/`, `*_test.exs` files, and files under `lib/mix/tasks/` are skipped."
      ]
    ]

  alias Credo.IssueMeta
  alias Llamex.Analysis.{AST, Source}

  @read_functions [:read, :read!]
  @value_functions %{
    Enum => [:map, :flat_map, :uniq],
    MapSet => [:new, :to_list]
  }

  @impl true
  def run(source_file, params \\ []) do
    if Source.skip_tests?(source_file, params, __MODULE__) do
      []
    else
      ast = AST.ast(source_file)
      issue_meta = IssueMeta.for(source_file, params)
      functions = AST.functions(ast)
      helpers = value_helpers(functions)

      functions
      |> Enum.flat_map(&issues_for_function(&1, helpers, issue_meta))
      |> Enum.uniq_by(&{&1.line_no, &1.trigger})
    end
  end

  # Local functions that return values read from Ash, in any clause.
  defp value_helpers(functions) do
    for function <- functions,
        read_values?(last_expression(function.do_block)),
        into: MapSet.new(),
        do: function.name
  end

  defp issues_for_function(function, helpers, issue_meta) do
    values = value_variables(function.do_block, helpers)

    AST.walk(function.do_block, fn node ->
      with %{module_name: "Ash.Query", function: :filter, args: args} = call <-
             AST.call_identity(node),
           [source | _] <- Enum.flat_map(args, &read_value_pins(&1, values, helpers)) do
        format_issue(issue_meta,
          message:
            "#{source} is read from Ash only to filter another query. Filter through a relationship or with exists/2 instead",
          trigger: source,
          line_no: call.line
        )
      else
        _ -> nil
      end
    end)
  end

  # Variables in the function body assigned values read from Ash.
  defp value_variables(body, helpers) do
    body
    |> AST.walk(fn
      {:=, _, [left, right]} ->
        name = AST.variable_name(left)
        if name && (read_values?(right) or helper_call?(right, helpers)), do: name

      _ ->
        nil
    end)
    |> MapSet.new()
  end

  defp read_value_pins(arg, values, helpers) do
    AST.walk(arg, fn
      {:^, _, [pinned]} -> pinned_source(unwrap_to_list(pinned), values, helpers)
      _ -> nil
    end)
  end

  defp unwrap_to_list(expression) do
    case AST.call_identity(expression) do
      %{module: MapSet, function: :to_list, args: [inner]} -> inner
      _ -> expression
    end
  end

  defp pinned_source(expression, values, helpers) do
    name = AST.variable_name(expression)

    cond do
      name && MapSet.member?(values, name) ->
        Atom.to_string(name)

      helper_call?(expression, helpers) ->
        "#{AST.call_to_string(expression)}/#{length(elem(expression, 2))}"

      read_values?(expression) ->
        "the pinned value"

      true ->
        nil
    end
  end

  defp helper_call?({name, _, args}, helpers) when is_atom(name) and is_list(args),
    do: MapSet.member?(helpers, name)

  defp helper_call?(_, _helpers), do: false

  # A pipe chain that reads from Ash and ends by mapping the records to values.
  defp read_values?({:|>, _, [input, right]}) do
    value_call?(right) and contains_read?(input)
  end

  defp read_values?(_), do: false

  defp value_call?(node) do
    case AST.call_identity(node) do
      %{module: module, function: function} -> function in Map.get(@value_functions, module, [])
      nil -> false
    end
  end

  defp contains_read?({:|>, _, [input, right]}), do: ash_read?(right) or contains_read?(input)
  defp contains_read?(node), do: ash_read?(node)

  defp ash_read?(node) do
    case AST.call_identity(node) do
      %{module_name: "Ash", function: function} -> function in @read_functions
      _ -> false
    end
  end

  defp last_expression(body), do: body |> AST.block_expressions() |> List.last()
end
