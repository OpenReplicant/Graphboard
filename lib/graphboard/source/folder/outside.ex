defmodule Graphboard.Source.Folder.Outside do
  @moduledoc """
  Runs a reader of papers as a process of its own, since strangers wrote what it reads. It has a directory with nothing in it but the
  paper, 60 s, 1 GB of memory and 50 MB to write, none of our environment, and no network where the system lets anybody take that away
  (`walls/0`). It is started without a shell seeing a name from outside: the paper is always called `in`.
  """

  @seconds 60
  @memory_kb 1_000_000
  # in blocks of 512 bytes
  @writes 100_000

  # "$@" is the seconds, and the program and its arguments as they are given, never read as shell
  @start """
  ulimit -c 0; ulimit -v #{@memory_kb}; ulimit -f #{@writes}
  ulimit -t "$1"
  exec env -i PATH="$PATH" LANG=C.UTF-8 timeout -s KILL "$@" </dev/null >out 2>err
  """

  @doc "What to put before a program so that it has no network: `[]` where the system does not allow it (Ubuntu, for programs it has no profile for)."
  def walls do
    {_, status} = System.cmd("unshare", ["-rn", "true"], stderr_to_stdout: true)
    if status == 0, do: ["unshare", "-rn"], else: []
  rescue
    ErlangError -> []
  end

  @doc "`{:ok, what it wrote}`, or `{:error, why}` in words for a person. `dir` holds the paper as `in`."
  def run(dir, walls, [program | _] = command, seconds \\ @seconds) do
    if !System.find_executable(program), do: raise("#{program} is needed to read this folder, and is not installed")
    {_, status} = System.cmd("/bin/sh", ["-c", @start, "sh", to_string(seconds) | walls ++ command], cd: dir)
    said = dir |> Path.join("err") |> File.read!() |> String.replace_invalid()

    case status do
      0 -> {:ok, dir |> Path.join("out") |> File.read!()}
      137 -> {:error, "reading it took longer than #{seconds} s"}
      # SIGXFSZ, or the program saw its last write fail
      _ when status == 153 -> {:error, "there is more than #{div(@writes * 512, 1_000_000)} MB in it once unpacked"}
      _ -> {:error, {status, said}}
    end
  end
end
