defmodule Graphboard.HTTP do
  @moduledoc "JSON sent to another server, and its answer, within a time and a size. No redirect is followed, so a key goes only where it was meant to."

  @most 10_000_000

  @doc "`{:ok, what the answer holds}` (`nil` when it is empty) or `{:error, why}`. Options: `:timeout` (ms, for all of it) `:key` (a bearer key) and `:type` (of what is sent, JSON when it is not said)."
  def post(url, body, opts) do
    # in a process of its own: an answer that comes too late is a message to nobody
    task =
      Task.async(fn ->
        send_and_read(url, JSON.encode!(body), opts[:key], to_charlist(opts[:type] || "application/json"))
      end)

    case Task.yield(task, opts[:timeout]) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      nil -> {:error, "no answer from #{where(url)} within #{opts[:timeout] / 1000} s"}
    end
  end

  @doc """
  Whether a server that others wait for is there: it answers at `url`, its health address, within a second, and does not say 503 (it is still
  starting). One that has no such address is there too.
  """
  def up?(url) do
    http = [timeout: 1_000, connect_timeout: 1_000, autoredirect: false]
    http = if String.starts_with?(url, "https:"), do: [{:ssl, :httpc.ssl_verify_host_options(true)} | http], else: http

    case :httpc.request(:get, {to_charlist(url), []}, http, []) do
      {:ok, {{_, status, _}, _, _}} -> status != 503
      _ -> false
    end
  end

  defp send_and_read(url, body, key, type) do
    headers = if key, do: [{~c"authorization", ~c"Bearer #{key}"}], else: []
    http = [connect_timeout: 5_000, autoredirect: false]
    http = if String.starts_with?(url, "https:"), do: [{:ssl, :httpc.ssl_verify_host_options(true)} | http], else: http
    options = [sync: false, stream: :self, body_format: :binary]

    case :httpc.request(:post, {to_charlist(url), headers, type, body}, http, options) do
      {:ok, ref} -> read(ref, url, [], 0)
      {:error, why} -> {:error, "#{where(url)}: #{inspect(why)}"}
    end
  end

  # only an answer of 200 comes in parts
  defp read(ref, url, parts, size) do
    receive do
      {:http, {^ref, :stream_start, _}} ->
        read(ref, url, parts, size)

      {:http, {^ref, :stream, part}} when size + byte_size(part) > @most ->
        :httpc.cancel_request(ref)
        {:error, "the answer of #{where(url)} is larger than #{div(@most, 1_000_000)} MB"}

      {:http, {^ref, :stream, part}} ->
        read(ref, url, [parts | part], size + byte_size(part))

      {:http, {^ref, :stream_end, _}} ->
        decode(IO.iodata_to_binary(parts), url)

      {:http, {^ref, {{_, status, _}, _, body}}} when status in 200..299 ->
        decode(body, url)

      {:http, {^ref, {{_, status, _}, _, body}}} ->
        {:error, "#{where(url)} answered #{status}: #{body |> binary_slice(0, 200) |> String.replace_invalid()}"}

      {:http, {^ref, {:error, {:failed_connect, why}}}} ->
        {:error, "no connection to #{where(url)}: #{inspect(List.last(why))}"}

      {:http, {^ref, {:error, why}}} ->
        {:error, "no answer from #{where(url)}: #{inspect(why)}"}
    end
  end

  defp decode(text, url) do
    if String.trim(text) == "" do
      {:ok, nil}
    else
      with {:error, _} <- JSON.decode(text), do: {:error, "the answer of #{where(url)} is not JSON"}
    end
  end

  defp where(url), do: URI.parse(url).authority
end
