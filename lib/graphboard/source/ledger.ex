defmodule Graphboard.Source.Ledger do
  @moduledoc """
  What was said to an agent and what it answered, from the ledger of a Cascode loop (a file of JSON lines): `FILE NAME [PERSON]`. It is private: give
  it a board of its own.

  The loop can write the same as it goes (`Cascode.System2.Graphboard`), under the same names and in the same words, so that reading its ledger only adds
  what it could not. An answer that was called bad is left out, and forgotten if it was read before.
  """
  @behaviour Graphboard.Source

  @said 3_000

  @impl true
  def board, do: "conversations"

  @impl true
  def read([file, name]), do: read([file, name, "The person"])
  def read([file, name, person]), do: file |> File.read!() |> read(name, person)

  @doc "What `Graphboard.Graph.add/3` takes, from the ledger's text, and what is to be forgotten. `name` tells this ledger's turns from another's, `person` is who asked."
  def read(text, name, person) do
    lines = for line <- String.split(text, "\n", trim: true), {:ok, %{"entry" => %{}} = l} <- [JSON.decode(line)], do: l

    bad =
      for %{"entry" => %{"kind" => "outcome", "outcome" => %{"result" => "bad"}} = e} <- lines,
          uniq: true,
          do: e["decision"]

    turns = for l <- lines, l["seq"] not in bad, t <- turn(l, name, person), do: t

    %{
      "origin" => "conversation",
      "nodes" => for(t <- turns, do: %{"type" => "Turn", "key" => t.key, "name" => t.title}),
      "documents" =>
        for(
          t <- turns,
          do: %{
            "uri" => "ledger:#{t.key}",
            "title" => t.title,
            "text" => t.text,
            "about" => ["Turn", t.key],
            "said_at" => t.at
          }
        ),
      "forget" => %{
        "nodes" => for(n <- bad, do: ["Turn", "#{name}/#{n}"]),
        "documents" => for(n <- bad, do: "ledger:#{name}/#{n}")
      }
    }
  end

  # a decision that was answered in words; one that was stopped has none
  defp turn(%{"entry" => %{"kind" => "decision", "action" => action} = d, "seq" => seq, "at" => at}, name, person) do
    with true <- is_binary(action),
         %{"input" => %{"text" => asked}, "by" => %{"text" => answer}} when is_binary(asked) and is_binary(answer) <- d do
      title = asked |> String.split() |> Enum.join(" ") |> String.slice(0, 80)
      text = "On #{minute(at)} #{person} wrote: #{cut(asked)}\nThe assistant answered: #{cut(answer)}"
      [%{key: "#{name}/#{seq}", at: at, title: title, text: text}]
    else
      _ -> []
    end
  end

  defp turn(_, _name, _person), do: []

  defp minute(at) do
    {:ok, at, _} = DateTime.from_iso8601(at)
    Calendar.strftime(at, "%Y-%m-%d %H:%M UTC")
  end

  defp cut(text), do: if(String.length(text) > @said, do: String.slice(text, 0, @said) <> " [cut]", else: text)
end
