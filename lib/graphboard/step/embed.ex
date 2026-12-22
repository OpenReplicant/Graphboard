defmodule Graphboard.Step.Embed do
  @moduledoc """
  Gives passages their vectors (`Graphboard.Embedder`), by which recall finds what is alike without the same words. It needs `write` on a
  board. After a change of model, start it again: every passage is then done anew.
  """
  @behaviour Graphboard.Step
  alias Graphboard.{DB, Embedder}

  # few at a time, so that a question does not wait long for its turn
  @at_once 4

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
        |> Enum.chunk_every(@at_once)
        |> Enum.reduce_while(:ok, fn passages, :ok ->
          case embed(passages, step) do
            {:ok, _} -> {:cont, :ok}
            error -> {:halt, error}
          end
        end)

      {:ok, _} ->
        {:error, :forbidden}

      error ->
        error
    end
  end

  # one that was replaced in the meantime is not there to be changed, and its document is in the stream again
  defp embed(passages, step) do
    with {:ok, vectors} <- Embedder.passages(passages) do
      DB.as(step["principal"], fn ->
        DB.all(
          "update graphboard.passage p set embedding = x.v::public.vector from unnest($1::text[], $2::text[]) x(id, v) where p.id = x.id::uuid",
          [Enum.map(passages, & &1["id"]), vectors]
        )
      end)
    end
  end
end
