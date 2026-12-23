defmodule Graphboard.Source.Ledger do
  @moduledoc "What was said to an agent and what it answered, from the ledger of a Cascode loop (a file of JSON lines). It is private: give it a board of its own."
  @behaviour Graphboard.Source

  @impl true
  def board, do: "conversations"

  @impl true
  def read([file, name]), do: file |> File.read!() |> read(name)

  @doc "What `Graphboard.Graph.add/3` takes, from the ledger's text. `name` tells this ledger's turns from another's."
  def read(text, name) do
    turns =
      for line <- String.split(text, "\n", trim: true),
          {:ok, %{"entry" => %{"kind" => "decision", "input" => %{"text" => asked}} = d} = at} when is_binary(asked) <-
            [JSON.decode(line)],
          do: %{
            key: "#{name}/#{at["seq"]}",
            at: at["at"] || at["time"],
            asked: asked,
            answer: d["by"]["text"],
            tier: d["tier"]
          }

    %{
      "origin" => "ledger",
      "nodes" =>
        for(
          t <- turns,
          do: %{
            "type" => "Turn",
            "key" => t.key,
            "name" => t.asked |> String.replace("\n", " ") |> String.slice(0, 80),
            "props" => %{"answered_by" => t.tier}
          }
        ),
      "documents" =>
        for(
          t <- turns,
          do: %{
            "uri" => "ledger:#{t.key}",
            "title" => String.slice(t.asked, 0, 80),
            "text" => "Asked: #{t.asked}\n\nAnswered: #{t.answer || "(nothing)"}",
            "about" => ["Turn", t.key],
            "said_at" => t.at
          }
        )
    }
  end
end
