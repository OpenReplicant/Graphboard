defmodule Graphboard.Condition do
  @moduledoc """
  Conditions over JSON, as data. They are those of the Cascade Skills standard, so one written for a skill means the same here:
  `%{"field" => "dotted.path", op => value}` with one op, or `%{"all" => [...]}`, `%{"any" => [...]}`, `%{"not" => condition}`.

  The ops: `eq`, `ne`; `in` (one of a list); `gt`, `lt` (numbers alone); `exists` (true or false); `matches` (a text in which the regular
  expression finds a match). A field that is not there meets only `"exists" => false`.
  """
  @ops ~w(exists eq ne in gt lt matches)

  @doc "Whether this is a condition."
  def valid?(%{"all" => list} = c) when is_list(list) and map_size(c) == 1, do: Enum.all?(list, &valid?/1)
  def valid?(%{"any" => list} = c) when is_list(list) and map_size(c) == 1, do: Enum.all?(list, &valid?/1)
  def valid?(%{"not" => one} = c) when map_size(c) == 1, do: valid?(one)

  def valid?(%{"field" => path} = c) when is_binary(path) and map_size(c) == 2 do
    [{op, value}] = c |> Map.delete("field") |> Map.to_list()

    case op do
      "exists" -> is_boolean(value)
      "in" -> is_list(value)
      op when op in ["gt", "lt"] -> is_number(value)
      "matches" -> is_binary(value) and match?({:ok, _}, Regex.compile(value, "u"))
      op -> op in @ops
    end
  end

  def valid?(_), do: false

  @doc "Whether `input` meets it."
  def met?(input, %{"all" => list}), do: Enum.all?(list, &met?(input, &1))
  def met?(input, %{"any" => list}), do: Enum.any?(list, &met?(input, &1))
  def met?(input, %{"not" => one}), do: not met?(input, one)

  def met?(input, %{"field" => path} = c) do
    [{op, value}] = c |> Map.delete("field") |> Map.to_list()
    holds?(op, at(input, String.split(path, ".")), value)
  end

  defp holds?("exists", got, value), do: got != :missing == value
  defp holds?(_, :missing, _), do: false
  defp holds?("eq", got, value), do: got == value
  defp holds?("ne", got, value), do: got != value
  defp holds?("in", got, value), do: got in value
  defp holds?("gt", got, value), do: is_number(got) and got > value
  defp holds?("lt", got, value), do: is_number(got) and got < value

  defp holds?("matches", got, value),
    do: is_binary(got) and String.valid?(got) and Regex.match?(Regex.compile!(value, "u"), got)

  defp at(value, []), do: value
  defp at(%{} = map, [key | rest]) when is_map_key(map, key), do: at(Map.fetch!(map, key), rest)
  defp at(_, _), do: :missing
end
