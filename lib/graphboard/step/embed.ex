defmodule Graphboard.Step.Embed do
  @moduledoc """
  Gives passages their vectors (`Graphboard.Embedder`), by which recall finds what is alike without the same words. It needs `write` on a
  board. After a change of model, start it again: every passage is then done anew.
  """
  @behaviour Graphboard.Step
  alias Graphboard.{DB, Embedder}

  @impl true
  def wants, do: %{"what" => ["document"], "op" => ["added", "changed"]}

  @impl true
  def run(changes, step) do
    may = fn -> DB.one("select $1::text::uuid in (select graphboard.may(2)) as may", [step["board"]]) end

    case DB.as(step["principal"], may) do
      {:ok, %{"may" => true}} ->
        changes
        |> Enum.flat_map(& &1["passages"])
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

  # One at a time, so that a question waits for one at most: a small server takes what it is sent in turn. A passage that was
  # replaced in the meantime is not there to be changed, and its document is in the stream again.
  defp embed(passage, step) do
    with {:ok, vector} <- Embedder.passage(passage) do
      sql = "update graphboard.passage set embedding = $2::text::public.vector where id = $1::text::uuid"
      DB.as(step["principal"], fn -> DB.all(sql, [passage["id"], vector]) end)
    end
  end
end
