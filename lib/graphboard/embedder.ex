defmodule Graphboard.Embedder do
  @moduledoc """
  Texts as vectors that are near each other when the texts are alike, from a server with OpenAI's `/v1/embeddings` at
  `GRAPHBOARD_EMBEDDER_URL`. The words put before a question are those of Qwen3-Embedding; the table takes 1,024 numbers.
  Without a URL there is no `embed` step, and recall goes by words and names alone.
  """

  @ask "Instruct: Given a question, retrieve the passage that answers it\nQuery: "
  # a passage can wait for a server that has to wake; how long a question does is a setting, since a recall does without likeness then
  @passage 120_000
  @size 1024

  @doc "The server's address, with or without the `/v1` of its API (none, no `embed` step and no recall by likeness), its model, and how many ms a recall waits for a question's vector."
  def set(url, model, wait \\ 1_000) do
    url = if url not in [nil, ""], do: url |> String.trim_trailing("/") |> String.replace_suffix("/v1", "")
    Application.put_env(:graphboard, :embedder_url, url)
    Application.put_env(:graphboard, :embedder_model, model)
    Application.put_env(:graphboard, :embedder_wait, wait)
  end

  def url, do: Application.get_env(:graphboard, :embedder_url)

  @doc "The vector of a question as Postgres reads it, or `nil` when there is no embedder, or none that answers in time."
  def question(text) do
    with url when url != nil <- url(),
         {:ok, vector} <-
           vector(url, @ask <> String.slice(text, 0, 4_000), Application.get_env(:graphboard, :embedder_wait)) do
      vector
    else
      _ -> nil
    end
  end

  @doc "`{:ok, vector}` of a passage (`%{\"head\", \"text\"}`), or `{:error, why}`."
  def passage(passage), do: vector(url(), String.slice("#{passage["head"]}\n#{passage["text"]}", 0, 4_000), @passage)

  defp vector(url, text, timeout) do
    body = %{"model" => Application.get_env(:graphboard, :embedder_model), "input" => [text]}

    with {:ok, answer} <- Graphboard.HTTP.post(url <> "/v1/embeddings", body, timeout: timeout) do
      with %{"data" => [%{"embedding" => vector}]} when length(vector) == @size <- answer,
           true <- Enum.all?(vector, &is_number/1) do
        {:ok, JSON.encode!(vector)}
      else
        _ -> {:error, "the embedder does not give a vector of #{@size} numbers"}
      end
    end
  end
end
