defmodule Graphboard.Source.Input do
  @moduledoc """
  What the sources that read a description of something share: a file of bounded size, YAML, and values that the graph takes.
  What is wrong with a file is raised, in words.
  """

  # the most that a description may be, and the most values that a YAML file may expand to through its aliases
  @bytes 20_000_000
  @values 500_000
  @text 10_000
  @wait 30_000
  # 1 GB on a 64-bit machine
  @words 128_000_000

  @doc "The text of a file: a regular file of at most `:most` bytes (20 MB), in UTF-8, without a byte order mark."
  def file!(path, most \\ @bytes) do
    text = path |> bytes!(most) |> String.trim_leading("\uFEFF")
    if String.valid?(text), do: text, else: raise("#{path} is not UTF-8")
  end

  @doc "The bytes of a regular file of at most `most`."
  def bytes!(path, most) do
    case File.stat(path) do
      {:ok, %{type: :regular, size: size}} when size <= most -> File.read!(path)
      {:ok, %{type: :regular}} -> raise "#{path} is larger than #{div(most, 1_000_000)} MB"
      {:ok, _} -> raise "#{path} is not a file"
      {:error, why} -> raise "#{path}: #{:file.format_error(why)}"
    end
  end

  @doc """
  The documents of a YAML text (JSON is one too). No atom is made of what is in it, and nothing is fetched. It is read in a process of
  its own, with a bound on its time and memory: yamerl takes time by the square of how deeply a text is nested.
  """
  def yaml!(text, path) do
    {:ok, _} = Application.ensure_all_started(:yaml_elixir)

    # yamerl 0.10.0 gives another value than the one meant for an alias inside brackets: better refused than read wrongly
    if text =~ ~r/[\[{,][ \t]*\*[A-Za-z0-9_\-]+[ \t]*[\]},]/,
      do: raise("#{path}: an alias inside [ ] or { } is not read")

    {pid, ref} =
      :erlang.spawn_opt(
        fn -> exit({:read, YamlElixir.read_all_from_string(text, max_nodes: @values)}) end,
        [:monitor, max_heap_size: %{size: @words, kill: true, error_logger: false}]
      )

    receive do
      {:DOWN, ^ref, :process, ^pid, {:read, {:ok, documents}}} ->
        documents

      {:DOWN, ^ref, :process, ^pid, {:read, {:error, e}}} ->
        raise "#{path} is not YAML that is understood: #{String.slice(Exception.message(e), 0, 200)}"

      {:DOWN, ^ref, :process, ^pid, _} ->
        raise "#{path} is not YAML that can be read: it takes too much memory, or what reads it failed"
    after
      @wait ->
        Process.exit(pid, :kill)
        raise "#{path} takes more than #{div(@wait, 1000)} s to read"
    end
  end

  @doc "A text without the character that Postgres does not keep, and no longer than `most`."
  def text(text, most \\ @text)

  def text(text, most) when is_binary(text),
    do: text |> String.replace(<<0>>, "") |> String.slice(0, most)

  def text(x, most) when is_number(x) or is_boolean(x), do: text(to_string(x), most)
  def text(_, _), do: ""

  @doc "A map without what says nothing."
  def props(pairs), do: for({k, v} <- pairs, v not in [nil, "", []], into: %{}, do: {k, v})

  @doc "The name under which what a file says is kept: the one given, else the file's, without what joins it to the keys."
  def name(path, nil), do: name(path, Path.basename(path))
  def name(_, given), do: given |> String.replace("#", "-") |> text(200)

  @doc "What was left out, told in one line each: `{what, the names of it}`."
  def say(left) do
    for {what, names} <- left, names != [] do
      most = names |> Enum.frequencies() |> Enum.sort_by(fn {name, n} -> {-n, name} end)

      "#{what}: #{length(names)} (" <>
        Enum.map_join(Enum.take(most, 8), ", ", fn
          {name, 1} -> name
          {name, n} -> "#{name} #{n} times"
        end) <> if(length(most) > 8, do: ", and more)", else: ")")
    end
  end
end
