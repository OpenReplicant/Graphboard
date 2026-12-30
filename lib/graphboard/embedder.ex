defmodule Graphboard.Embedder do
  @moduledoc """
  Texts as vectors that are near each other when the texts are alike, from a server with OpenAI's `/v1/embeddings` at
  `GRAPHBOARD_EMBEDDER_URL`. The words put before a question are those of Qwen3-Embedding; the table takes 1,024 numbers.
  Without a URL there is no `embed` step, and recall goes by words and names alone.
  """

  @ask "Instruct: Given a question, retrieve the passage that answers it\nQuery: "
  # a passage can wait for a server that has to start
  @passage 120_000
  @size 1024

  @doc "The server's address, with or without the `/v1` of its API (none, no `embed` step and no recall by likeness), its model, and how many ms a recall waits at the most for a question's vector."
  def set(url, model, wait \\ 5_000) do
    url = if url not in [nil, ""], do: url |> String.trim_trailing("/") |> String.replace_suffix("/v1", "")
    Application.put_env(:graphboard, :embedder_url, url)
    Application.put_env(:graphboard, :embedder_model, model)
    Application.put_env(:graphboard, :embedder_wait, wait)
  end

  def url, do: Application.get_env(:graphboard, :embedder_url)

  @doc "The model asked for there: its name is kept with each vector."
  def model, do: Application.get_env(:graphboard, :embedder_model)

  @doc """
  The vector of a question as Postgres reads it, or `nil` when there is no embedder that answers. Its health is asked first (`/health`, as llama.cpp and
  vLLM have it): one that is away or still starting is not waited for, and one that is well is, also when it slept and has to wake.
  """
  def question(text) do
    with url when url != nil <- url(),
         true <- Graphboard.HTTP.up?(url <> "/health"),
         {:ok, vector} <-
           vector(url, @ask <> String.slice(text, 0, 4_000), Application.get_env(:graphboard, :embedder_wait)) do
      JSON.encode!(vector)
    else
      _ -> nil
    end
  end

  @doc "`{:ok, vector}` of a passage (`%{\"head\", \"text\"}`), or `{:error, why}`."
  def passage(passage), do: vector(url(), String.slice("#{passage["head"]}\n#{passage["text"]}", 0, 4_000), @passage)

  @doc """
  How alike a question is to each of some short texts, from -1 to 1, or `nil` when there is no embedder that answers. `task` says in a sentence what is looked for.
  """
  def alike(task, question, texts) do
    with url when url != nil <- url(),
         true <- Graphboard.HTTP.up?(url <> "/health"),
         {:ok, [asked | vectors]} <- vectors(url, ["Instruct: #{task}\nQuery: #{question}" | texts]) do
      Enum.map(vectors, &cosine(asked, &1))
    else
      _ -> nil
    end
  end

  defp vectors(url, texts) do
    texts
    |> Enum.chunk_every(32)
    |> Enum.reduce_while({:ok, []}, fn some, {:ok, had} ->
      body = %{"model" => model(), "input" => some}

      case Graphboard.HTTP.post(url <> "/v1/embeddings", body, timeout: @passage) do
        {:ok, %{"data" => data}} when length(data) == length(some) ->
          {:cont, {:ok, had ++ Enum.map(data, & &1["embedding"])}}

        _ ->
          {:halt, :error}
      end
    end)
  end

  defp cosine(a, b) do
    dot = fn x, y -> Enum.zip_reduce(x, y, 0, fn p, q, sum -> sum + p * q end) end
    dot.(a, b) / :math.sqrt(dot.(a, a) * dot.(b, b))
  end

  defp vector(url, text, timeout) do
    body = %{"model" => model(), "input" => [text]}

    with {:ok, answer} <- Graphboard.HTTP.post(url <> "/v1/embeddings", body, timeout: timeout) do
      with %{"data" => [%{"embedding" => vector}]} when length(vector) == @size <- answer,
           true <- Enum.all?(vector, &is_number/1) do
        {:ok, vector}
      else
        _ -> {:error, "the embedder does not give a vector of #{@size} numbers"}
      end
    end
  end
end
