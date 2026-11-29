defmodule Llamex.Check.NoAshReadForCount do
  @moduledoc """
  Flags Ash reads that are only used to count records.
  """

  use Credo.Check,
    base_priority: :normal,
    category: :warning,
    param_defaults: [skip_tests: true],
    explanations: [
      check: """
      Ash.read!/1 (or Ash.read/1) loads and decodes every matching record.
      Passing that result straight to `length/1` or `Enum.count/1` throws all
      of that work away just to get a number, and the cost grows with the
      table.

      `Ash.count!/1` (or `Ash.count/1`) asks the data layer for the number
      directly, as a `count(*)` query.

      Replace `query |> Ash.read!() |> length()` with
      `query |> Ash.count!()`.
      """,
      params: [
        skip_tests:
          "When true, files under `test/`, `*_test.exs` files, and files under `lib/mix/tasks/` are skipped."
      ]
    ]

  alias Credo.IssueMeta
  alias Llamex.Analysis.{AST, Source}

  @message "Use Ash.count/1 instead of counting the records of an Ash read"
  @read_functions [:read, :read!]

  @impl true
  def run(source_file, params \\ []) do
    if Source.skip_tests?(source_file, params, __MODULE__) do
      []
    else
      ast = AST.ast(source_file)
      issue_meta = IssueMeta.for(source_file, params)

      AST.walk(ast, &count_issue(&1, issue_meta))
    end
  end

  defp count_issue({:|>, _, [input, right]}, issue_meta) do
    if count_call?(right, 0) and ash_read?(input) do
      issue_for(right, issue_meta)
    end
  end

  defp count_issue(node, issue_meta) do
    case AST.call_identity(node) do
      %{args: [input]} = call ->
        if count_call?(node, 1) and ash_read?(input), do: issue_for(call, issue_meta)

      _ ->
        nil
    end
  end

  defp count_call?(node, arity) do
    case AST.call_identity(node) do
      %{module: nil, function: :length, arity: ^arity} -> true
      %{module: Enum, function: :count, arity: ^arity} -> true
      _ -> false
    end
  end

  defp ash_read?({:|>, _, [_input, right]}), do: ash_read?(right)

  defp ash_read?(node) do
    case AST.call_identity(node) do
      %{module_name: "Ash", function: function} -> function in @read_functions
      _ -> false
    end
  end

  defp issue_for(%{} = call, issue_meta) do
    format_issue(issue_meta, message: @message, trigger: call.trigger, line_no: call.line)
  end

  defp issue_for(node, issue_meta), do: issue_for(AST.call_identity(node), issue_meta)
end
