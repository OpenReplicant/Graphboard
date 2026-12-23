defmodule Graphboard.Watch do
  @moduledoc """
  Keeps the graph in step with a source that can be looked at cheaply (`c:Graphboard.Source.look/1`), such as a folder with all below it:

      bin/graphboard-load http://127.0.0.1:8120 watch folder DIR office

  It looks every `GRAPHBOARD_WATCH_SECONDS` (2). What it sees by looking works on every disk, also one of another machine or of a container's
  host, where the system's own notices of changes often do not come. When something changed it waits until nothing more does, since a file may
  still be on its way, but no longer than fifteen looks. Then it gives the graph what is new and takes away what has gone, and the
  steps that want such changes are told as of any other.

  When the folder cannot be read or the graph does not answer, it says so once, tries again after 2, 4, 8 ... seconds, at most a minute, and
  nothing is lost: after a failure the graph is asked what it has.
  """

  @longest 60_000

  @doc "Goes on for ever. `give` is told what the source states now, and what it stated when that last went well (nil at first)."
  def run(source, args, give) do
    if not (Code.ensure_loaded?(source) and function_exported?(source, :look, 1)),
      do: raise("this source cannot be watched")

    every = every()
    IO.puts("watching #{Enum.join(args, " ")}, every #{every / 1000} s")
    go(new(source, args, give), every)
  end

  defp go(s, every) do
    s = step(s)
    Process.sleep(if s.failed > 0, do: min(every * 2 ** min(s.failed - 1, 10), max(@longest, every)), else: every)
    go(s, every)
  end

  @doc false
  def new(source, args, give),
    do: %{
      source: source,
      args: args,
      give: give,
      seen: nil,
      waited: 0,
      done: nil,
      before: nil,
      kept: nil,
      failed: 0,
      why: nil
    }

  @doc false
  # One look. The first time all is read at once
  def step(s) do
    look = s.source.look(s.args)

    cond do
      s.done == {:ok, look} -> %{s | seen: look, waited: 0, failed: 0, why: nil}
      s.done != nil and look != s.seen and s.waited < 15 -> %{s | seen: look, waited: s.waited + 1}
      true -> read(s, look)
    end
  rescue
    e -> failed(s, e)
  end

  defp read(s, look) do
    {stated, kept} = s.source.read(s.args, s.kept)
    # what a source says of itself is told when it is another than before
    said = stated["say"] || []
    before = s.before && s.before["say"]
    given = give(s, Map.put(stated, "say", if(said == before, do: [], else: said)))
    s = %{s | seen: look, waited: 0, kept: kept}

    case given do
      :ok -> %{s | done: {:ok, look}, before: stated, failed: 0, why: nil}
      # some of it may be in the graph: the next time all is given, and the graph is asked what it has
      {:error, e} -> %{failed(s, e) | done: nil, before: nil}
    end
  end

  defp give(s, stated) do
    s.give.(stated, s.before)
    :ok
  rescue
    e -> {:error, e}
  end

  defp failed(s, e) do
    why = Exception.message(e)
    if why != s.why, do: IO.puts("not now, and tried again: #{why}")
    %{s | failed: s.failed + 1, why: why}
  end

  defp every do
    case Float.parse(System.get_env("GRAPHBOARD_WATCH_SECONDS", "")) do
      {n, ""} when n > 0 -> round(n * 1000)
      _ -> 2_000
    end
  end
end
