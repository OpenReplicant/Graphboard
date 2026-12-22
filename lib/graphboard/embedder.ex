defmodule Graphboard.Embedder do
  @moduledoc """
  Texts as vectors that are near each other when the texts are alike, from a server with OpenAI's `/v1/embeddings` at
  `GRAPHBOARD_EMBEDDER_URL`. The words put before a question are those of Qwen3-Embedding; the table takes 1,024 numbers.
  Without a URL there is no `embed` step, and recall goes by words and names alone.
  """

  @ask "Instruct: Given a question, retrieve the passage that answers it\nQuery: "
  # a recall does without likeness rather than wait longer; a passage can wait for a server that has to wake
  @question 1_000
  @passages 120_000
  @size 1024

  def url, do: Application.get_env(:graphboard, :embedder_url)

  @doc "The vector of a question as Postgres reads it, or `nil` when there is no embedder, or none that answers in time."
  def question(text) do
    with url when url != nil <- url(),
         {:ok, [vector]} <- vectors(url, [@ask <> String.slice(text, 0, 4_000)], @question) do
      vector
    else
      _ -> nil
    end
  end

  @doc "`{:ok, vectors}`, one for each passage (`%{\"head\", \"text\"}`), in order, or `{:error, why}`."
  def passages(passages) do
    vectors(url(), Enum.map(passages, &String.slice("#{&1["head"]}\n#{&1["text"]}", 0, 4_000)), @passages)
  end

  defp vectors(url, texts, timeout) do
    body = %{"model" => Application.get_env(:graphboard, :embedder_model), "input" => texts}

    with {:ok, answer} <- Graphboard.HTTP.post(url <> "/v1/embeddings", body, timeout: timeout) do
      found =
        with %{"data" => data} when is_list(data) <- answer,
             do: for(%{"index" => i, "embedding" => v} <- Enum.sort_by(data, & &1["index"]), is_list(v), do: {i, v})

      cond do
        not is_list(found) or Enum.map(found, &elem(&1, 0)) != Enum.to_list(0..(length(texts) - 1)) ->
          {:error, "the embedder did not give a vector for each text"}

        Enum.any?(found, fn {_, v} -> length(v) != @size or not Enum.all?(v, &is_number/1) end) ->
          {:error, "the embedder does not give vectors of #{@size} numbers"}

        true ->
          {:ok, for({_, v} <- found, do: JSON.encode!(v))}
      end
    end
  end
end
