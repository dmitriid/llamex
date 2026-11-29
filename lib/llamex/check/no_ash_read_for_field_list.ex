defmodule Llamex.Check.NoAshReadForFieldList do
  @moduledoc """
  Flags Ash reads whose records are only mapped to the values of one field.
  """

  use Credo.Check,
    base_priority: :normal,
    category: :warning,
    param_defaults: [skip_tests: true],
    explanations: [
      check: """
      `Ash.read!/1` builds a full record for every row. Mapping the result
      straight to one field (`Enum.map(& &1.user_id)`) throws the rest of
      each record away.

      `Ash.list!/3` reads only the primary key and that field, and returns
      the values: `Ash.list!(query, :user_id)`. It keeps the query's filter,
      sort and limit.

      Two differences to keep in mind when switching:

      - `Ash.list!/3` leaves out `nil` values unless you pass
        `include_nil?: true`.
      - Pass `uniq?: true` instead of piping the values into `Enum.uniq/1`;
        the database then removes duplicates.
      """,
      params: [
        skip_tests:
          "When true, files under `test/`, `*_test.exs` files, and files under `lib/mix/tasks/` are skipped."
      ]
    ]

  alias Credo.IssueMeta
  alias Llamex.Analysis.{AST, Source}

  @impl true
  def run(source_file, params \\ []) do
    if Source.skip_tests?(source_file, params, __MODULE__) do
      []
    else
      ast = AST.ast(source_file)
      issue_meta = IssueMeta.for(source_file, params)

      AST.walk(ast, &field_list_issue(&1, issue_meta))
    end
  end

  defp field_list_issue({:|>, _, [input, right]}, issue_meta) do
    with %{args: [mapper]} = call <- AST.call_identity(right),
         true <- mapping_call?(call),
         field when not is_nil(field) <- accessed_field(mapper),
         true <- plain_read?(input) do
      issue_for(call, field, issue_meta)
    else
      _ -> nil
    end
  end

  defp field_list_issue(node, issue_meta) do
    with %{args: [input, mapper]} = call <- AST.call_identity(node),
         true <- mapping_call?(call),
         field when not is_nil(field) <- accessed_field(mapper),
         true <- plain_read?(input) do
      issue_for(call, field, issue_meta)
    else
      _ -> nil
    end
  end

  defp mapping_call?(%{module: Enum, function: :map}), do: true
  defp mapping_call?(%{module: MapSet, function: :new}), do: true
  defp mapping_call?(_call), do: false

  # `& &1.field`
  defp accessed_field({:&, _, [{{:., _, [{:&, _, [1]}, field]}, _, []}]}) when is_atom(field),
    do: field

  # `fn record -> record.field end`
  defp accessed_field({:fn, _, [{:->, _, [[{name, _, context}], body]}]})
       when is_atom(name) and is_atom(context) do
    case body do
      {{:., _, [{^name, _, ^context}, field]}, _, []} when is_atom(field) -> field
      _ -> nil
    end
  end

  defp accessed_field(_mapper), do: nil

  # An `Ash.read!/1` call, or a pipe that ends in one, with no
  # `Ash.Query.load/2` on the way: a loaded relationship is not a field
  # that `Ash.list!/3` can read.
  defp plain_read?({:|>, _, [input, right]}), do: read_call?(right) and not loads?(input)
  defp plain_read?(node), do: read_call?(node) and not loads?(node)

  defp read_call?(node) do
    match?(%{module_name: "Ash", function: :read!}, AST.call_identity(node))
  end

  defp loads?(ast) do
    ast
    |> AST.walk(fn node ->
      match?(%{module_name: "Ash.Query", function: :load}, AST.call_identity(node)) || nil
    end)
    |> Enum.any?()
  end

  defp issue_for(call, field, issue_meta) do
    format_issue(issue_meta,
      message:
        "Use Ash.list!(query, :#{field}) instead of reading records and mapping them to #{field}",
      trigger: call.trigger,
      line_no: call.line
    )
  end
end
