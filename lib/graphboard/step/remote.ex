defmodule Graphboard.Step.Remote do
  @moduledoc """
  A step at a URL, in any language. It is sent `{"step", "board", "changes"}` by POST, and answers with what `add` takes, or with nothing.
  The bearer key, if it wants one, is in the environment variable that the step names. `docs/steps.md` has an example.
  """
  @behaviour Graphboard.Step

  # a step may ask a language model on a slow machine
  @timeout 300_000

  @impl true
  def wants, do: %{}

  @impl true
  def run(changes, step) do
    body = %{"step" => step["name"], "board" => step["board_name"], "changes" => changes}

    with {:ok, key} <- key(step["key_from"]),
         {:ok, answer} <- Graphboard.HTTP.post(step["runs"], body, key: key, timeout: @timeout) do
      cond do
        answer == nil or answer == %{} -> :ok
        is_map(answer) -> {:add, answer}
        true -> {:error, "the answer is not what add takes"}
      end
    end
  end

  @doc false
  def key(nil), do: {:ok, nil}
  def key(from), do: with(nil <- System.get_env(from), do: {:error, "#{from} is not set"}) |> found()

  defp found({:error, _} = error), do: error
  defp found(key), do: {:ok, key}
end
