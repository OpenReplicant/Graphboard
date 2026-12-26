defmodule Graphboard.Grader do
  @moduledoc """
  How well each of a few passages answers a question, from a server with `/v1/rerank` at `GRAPHBOARD_GRADER_URL` (llama.cpp with `--rerank`, vLLM,
  Infinity). A small model reads the question and a passage together, which tells more than likeness does and takes longer, so it is asked only about
  the first places of a recall (`"graded"` of `Graphboard.Graph.recall/3`'s `:ranking`). Without a URL recall is as it was.
  """

  @doc "The server's address, with or without the `/v1` of its API (none, nothing is graded), its model, and how many ms a recall waits for it at the most."
  def set(url, model, wait \\ 2_000) do
    url = if url not in [nil, ""], do: url |> String.trim_trailing("/") |> String.replace_suffix("/v1", "")
    Application.put_env(:graphboard, :grader_url, url)
    Application.put_env(:graphboard, :grader_model, model)
    Application.put_env(:graphboard, :grader_wait, wait)
  end

  def url, do: Application.get_env(:graphboard, :grader_url)

  @doc """
  The grades of `texts` for `question`, in their order, higher for a better answer; or `nil` when there is no grader that answers in time. As with
  the embedder, its health is asked first, so that one which is away costs nothing.
  """
  def grades(_, []), do: nil

  def grades(question, texts) do
    body = %{"model" => Application.get_env(:graphboard, :grader_model), "query" => question, "documents" => texts}

    with url when url != nil <- url(),
         true <- Graphboard.HTTP.up?(url <> "/health"),
         {:ok, %{"results" => results}} when is_list(results) <-
           Graphboard.HTTP.post(url <> "/v1/rerank", body, timeout: Application.get_env(:graphboard, :grader_wait)),
         by = for(%{"index" => i, "relevance_score" => s} when is_number(s) <- results, into: %{}, do: {i, s}),
         grades = Enum.map(0..(length(texts) - 1), &by[&1]),
         true <- Enum.all?(grades) do
      grades
    else
      _ -> nil
    end
  end
end
