defmodule Graphboard.Step.Embed do
  @moduledoc """
  Gives passages their vectors (`Graphboard.Embedder`), by which recall finds what is alike without the same words. It needs `write` on a
  board. After a change of model, start it again: every passage is then done anew. Of a document that changed, only the passages that
  have none.
  """
  @behaviour Graphboard.Step
  alias Graphboard.{DB, Embedder, Embedding}

  @impl true
  def wants, do: %{"what" => ["document"], "op" => ["added", "changed"]}

  @impl true
  def run(changes, step) do
    may = fn -> DB.one("select $1::text::uuid in (select graphboard.may(2)) as may", [step["board"]]) end

    case DB.as(step["principal"], may) do
      {:ok, %{"may" => true}} ->
        # the stream has each document's beginning, where all its passages are done, so a new model gets to every one
        {added, changed} = Enum.split_with(changes, &(&1["op"] == "added"))
        added = Enum.flat_map(added, & &1["passages"])

        (added ++ (changed |> Enum.flat_map(& &1["passages"]) |> bare(step)))
        |> Enum.uniq_by(& &1["id"])
        |> Enum.reduce_while(:ok, fn passage, :ok ->
          with {:ok, _} <- embed(passage, step), do: {:cont, :ok}, else: (error -> {:halt, error})
        end)

      {:ok, _} ->
        {:error, :forbidden}

      error ->
        error
    end
  end

  defp bare([], _), do: []

  defp bare(passages, step) do
    sql =
      "select id from graphboard.passage p where id = any($1::text[]::uuid[]) and not exists (select from graphboard.embedding e where e.passage = p.id and e.model = $2)"

    {:ok, rows} = DB.as(step["principal"], fn -> DB.all(sql, [Enum.map(passages, & &1["id"]), Embedder.model()]) end)
    bare = MapSet.new(rows, & &1["id"])
    Enum.filter(passages, &(&1["id"] in bare))
  end

  # One at a time, so that a question waits for one at most: a small server takes what it is sent in turn. A passage that was
  # replaced in the meantime is not there to be changed, and its document is in the stream again.
  defp embed(passage, step) do
    with {:ok, vector} <- Embedder.passage(passage),
         do: DB.as(step["principal"], fn -> Embedding.passage(passage["id"], Embedder.model(), vector) end)
  end
end
