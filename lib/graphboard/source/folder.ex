defmodule Graphboard.Source.Folder do
  @moduledoc """
  A folder of papers: PDF, Word (.docx), plain text and Markdown. No model, and nothing is changed in the folder. Each file is a `Paper`,
  part of its `Folder`; its key is where it lies, beginning with the name that the folder is given here.

  What a file says of itself (title, who made it, when) is often wrong: a template's title, the name of whoever typed it. It is
  used only where the paper's own text says the same, and who made it is `provisional` even then. A file that cannot be read, or
  only in part, is there too, with the reason in `read`, and in words that a question finds.
  """
  @behaviour Graphboard.Source
  alias Graphboard.Source.Folder.{Outside, Word}

  @most_mb 100
  @most_text_mb 3

  # what a system or a program puts beside the papers
  @not_papers ~r/\A(\.|~\$|Thumbs\.db\z|desktop\.ini\z)/i

  @other %{
    ".doc" => "an old Word file: save it as .docx",
    ".xls" => "a spreadsheet",
    ".xlsx" => "a spreadsheet",
    ".ods" => "a spreadsheet",
    ".csv" => "a spreadsheet",
    ".eml" => "a mail",
    ".msg" => "a mail",
    ".jpg" => "a picture",
    ".jpeg" => "a picture",
    ".png" => "a picture",
    ".tif" => "a picture",
    ".tiff" => "a picture"
  }

  @impl true
  def board, do: "papers"

  @impl true
  def read([dir, name]) do
    if String.contains?(name, "/"), do: raise("the name of the folder has no / in it")
    {files, folders} = walk(dir, name <> "/")
    # as when a disk is not there: it is not what somebody would want forgotten
    if files == [], do: raise("there is nothing in #{dir}; the graph is left as it was")
    walls = Outside.walls()

    papers =
      files
      |> Task.async_stream(&paper(&1, walls), max_concurrency: min(System.schedulers_online(), 4), timeout: :infinity)
      |> Enum.map(fn {:ok, paper} -> paper end)

    %{
      "origin" => "folder",
      "under" => name <> "/",
      "nodes" =>
        for(f <- folders, do: %{"type" => "Folder", "key" => f, "name" => f}) ++
          Enum.map(papers, &thing/1) ++
          for(
            %{author: a} when a != nil <- papers,
            do: %{"type" => "Author", "key" => a, "name" => a, "status" => "provisional"}
          ),
      "edges" =>
        for(f <- folders, f != name <> "/", do: link(["Folder", f], "part_of", ["Folder", above(f)])) ++
          for(p <- papers, do: link(["Paper", p.key], "part_of", ["Folder", above(p.key)])) ++
          for(
            %{author: a} = p when a != nil <- papers,
            do: ["Paper", p.key] |> link("written_by", ["Author", a]) |> Map.put("status", "provisional")
          ),
      "documents" => Enum.map(papers, &document/1),
      "say" => say(papers, walls)
    }
  end

  defp link(a, relation, b), do: %{"source" => a, "relation" => relation, "target" => b}
  defp above(key), do: String.replace(key, ~r{[^/]+/?\z}, "")

  defp thing(p) do
    props = for k <- [:title, :pages, :date, :read], v = p[k], into: %{}, do: {to_string(k), v}
    %{"type" => "Paper", "key" => p.key, "name" => p.name, "props" => props}
  end

  defp document(p) do
    words = words(p.name)
    title = if p.title in [nil, words], do: words, else: "#{words}: #{p.title}"
    text = p.text || "#{p.key} is in the folder, but was #{p.read}."
    %{"uri" => p.key, "title" => title, "text" => text, "about" => ["Paper", p.key], "said_at" => p.date}
  end

  defp say(papers, walls) do
    {whole, rest} = Enum.split_with(papers, &(&1.read == "whole"))
    {part, none} = Enum.split_with(rest, & &1.text)

    ["#{length(whole)} papers read, #{length(part)} read in part, #{length(none)} not read"] ++
      for(p <- none, do: "#{p.key}: #{p.read}") ++
      for(p <- part, do: "#{p.key}: #{p.read}") ++
      if(walls == [], do: ["this system does not let the readers be kept from the network"], else: [])
  end

  # every file below `dir` as `{path, key, type}`, and every folder's key. Links are not followed: they may lead out of the folder
  defp walk(dir, key) do
    names = dir |> String.to_charlist() |> :file.list_dir_all() |> ok!(dir) |> Enum.map(&name/1) |> Enum.sort()

    names
    |> Enum.reject(&(&1 =~ @not_papers or (not String.valid?(&1) and &1 =~ ~r/\A\./)))
    |> Enum.reduce({[], [key]}, fn name, {files, folders} ->
      path = Path.join(dir, name)
      {:ok, %{type: type, size: size}} = File.lstat(path)
      key = key <> clean(name)

      if type == :directory do
        {more, below} = walk(path, key <> "/")
        {files ++ more, folders ++ below}
      else
        {files ++ [{path, key, type, size}], folders}
      end
    end)
  end

  defp ok!({:ok, x}, _), do: x
  defp ok!({:error, why}, dir), do: raise("#{dir} cannot be read: #{:file.format_error(why)}")

  # a name that is not UTF-8 comes as its bytes
  defp name(name) when is_binary(name), do: name
  defp name(name), do: List.to_string(name)

  defp paper({path, key, type, size}, walls) do
    name = key |> String.split("/") |> List.last()

    found =
      cond do
        type == :symlink -> {:error, "it is a link to somewhere else"}
        type != :regular -> {:error, "it is not a file"}
        size == 0 -> {:error, "it is empty"}
        size > @most_mb * 1_000_000 -> {:error, "it is larger than #{@most_mb} MB"}
        true -> alone(path, &kind(name |> Path.extname() |> String.downcase(), &1, walls))
      end

    found =
      with {:ok, text, _} when byte_size(text) > @most_text_mb * 1_000_000 <- found,
           do: {:error, "there are more than #{@most_text_mb} MB of text in it"}

    case found do
      {:ok, text, more} ->
        known(text, Map.merge(%{pages: nil, read: "whole", says: %{}}, more), key, name)

      {:error, why} ->
        %{key: key, name: name, title: nil, pages: nil, date: nil, author: nil, text: nil, read: "not read: " <> why}
    end
  end

  # a copy in a directory of its own, so that no reader sees the paper's name or its neighbours
  defp alone(path, fun) do
    dir = Path.join(System.tmp_dir!(), "graphboard-" <> Base.encode16(:crypto.strong_rand_bytes(8)))
    File.mkdir!(dir)
    File.chmod!(dir, 0o700)

    try do
      case File.cp(path, Path.join(dir, "in")) do
        :ok -> fun.(dir)
        {:error, why} -> {:error, to_string(:file.format_error(why))}
      end
    after
      File.rm_rf!(dir)
    end
  end

  defp kind(".pdf", dir, walls) do
    with {:ok, text} <- pdf(dir, walls, ["pdftotext", "-enc", "UTF-8", "in", "-"]),
         {:ok, info} <- pdf(dir, walls, ["pdfinfo", "-enc", "UTF-8", "-isodates", "in"]) do
      # it ends each page with a form feed, and puts the marks of some lists on lines of their own, before the list
      text = text |> tidy() |> String.replace(~r/^[ \t]*[•●▪■◦\x{F0B7}\x{F0A7}][ \t]*\n/mu, "")
      pages = text |> String.split("\f") |> Enum.drop(-1)
      empty = for {page, n} <- Enum.with_index(pages, 1), not (page =~ ~r/[\p{L}\p{N}]{2}/u), do: n
      said = for [_, k, v] <- Regex.scan(~r/^(\w+): +(.+)$/mu, String.replace_invalid(info)), into: %{}, do: {k, v}
      says = %{"title" => said["Title"], "creator" => said["Author"], "created" => said["CreationDate"]}
      read = if empty == [], do: "whole", else: "in part: no text on page #{runs(empty)} of #{length(pages)}"

      if length(empty) == length(pages),
        do: {:error, "its pages are pictures without text (scanned)"},
        else: {:ok, text, %{pages: length(pages), says: says, read: read}}
    end
  end

  defp kind(".docx", dir, walls) do
    part = fn name ->
      case Outside.run(dir, walls, ["unzip", "-p", "in", name]) do
        {:error, {_, _}} -> {:ok, nil}
        other -> other
      end
    end

    with <<0x50, 0x4B, _::binary>> <- start(dir),
         {:ok, document} when document not in [nil, ""] <- part.("word/document.xml"),
         {:ok, styles} <- part.("word/styles.xml"),
         {:ok, notes} <- part.("word/footnotes.xml"),
         {:ok, core} <- part.("docProps/core.xml"),
         {:ok, {text, says}} <-
           within(fn -> with {:ok, t} <- Word.text(document, styles, notes), do: {:ok, {t, Word.says(core)}} end) do
      if text =~ ~r/[\p{L}\p{N}]/u, do: {:ok, tidy(text), %{says: says}}, else: {:error, "there is no text in it"}
    else
      {:error, why} -> {:error, why}
      <<0xD0, 0xCF, _::binary>> -> {:error, "it is locked with a password, or an old Word file under a new name"}
      _ -> {:error, "it is broken, or not a Word file"}
    end
  end

  defp kind(ext, dir, _) when ext in [".txt", ".md", ".markdown"] do
    text = dir |> Path.join("in") |> File.read!() |> decode()

    cond do
      text == nil -> {:error, "it is not text"}
      text =~ ~r/[\p{L}\p{N}]/u -> {:ok, tidy(text), %{}}
      true -> {:error, "there is no text in it"}
    end
  end

  defp kind(ext, _, _), do: {:error, "it is #{@other[ext] || "of a kind that is not read"}"}

  defp pdf(dir, walls, command) do
    case Outside.run(dir, walls, command) do
      {:error, {_, said}} ->
        if said =~ "Incorrect password",
          do: {:error, "it is locked with a password"},
          else: {:error, "it is broken, or not a PDF"}

      other ->
        other
    end
  end

  # Erlang's own XML parser cannot be taken over by a paper, but could be kept busy by one
  defp within(fun) do
    {pid, ref} =
      spawn_monitor(fn ->
        Process.flag(:max_heap_size, %{size: div(2_000_000_000, 8), kill: true, error_logger: false})
        exit({:shutdown, fun.()})
      end)

    receive do
      {:DOWN, ^ref, _, _, {:shutdown, answer}} -> answer
      {:DOWN, ^ref, _, _, _} -> {:error, "it takes too much memory to read"}
    after
      60_000 ->
        Process.exit(pid, :kill)
        {:error, "reading it took longer than 60 s"}
    end
  end

  defp start(dir), do: File.open!(Path.join(dir, "in"), [:read, :binary], &IO.binread(&1, 8))

  defp decode(<<0xEF, 0xBB, 0xBF, text::binary>>), do: decode(text)
  defp decode(<<0xFF, 0xFE, text::binary>>), do: utf16(text, :little)
  defp decode(<<0xFE, 0xFF, text::binary>>), do: utf16(text, :big)

  defp decode(text) do
    cond do
      String.contains?(text, <<0>>) -> nil
      String.valid?(text) -> text
      # Windows writes some marks where Latin-1 has nothing
      true -> for <<c <- text>>, into: "", do: <<windows(c)::utf8>>
    end
  end

  defp utf16(text, end_) do
    case :unicode.characters_to_binary(text, {:utf16, end_}) do
      text when is_binary(text) -> text
      _ -> nil
    end
  end

  @windows %{
    0x80 => ?€,
    0x85 => ?…,
    0x91 => ?‘,
    0x92 => ?’,
    0x93 => ?“,
    0x94 => ?”,
    0x95 => ?•,
    0x96 => ?–,
    0x97 => ?—
  }
  defp windows(c), do: Map.get(@windows, c, c)

  defp tidy(text),
    do:
      text
      |> String.replace_invalid()
      |> String.replace(~r/\r\n?/, "\n")
      |> String.replace(~r/[\x00-\x08\x0B\x0E-\x1F\x7F]/, "")

  # what is known of a paper that was read
  defp known(text, more, key, name) do
    start = text |> String.slice(0, 3_000) |> plain()
    everything = plain(text)

    title =
      more.says["title"] |> claim() |> then(&if(&1 && String.contains?(start, plain(&1)), do: &1)) || heading(text)

    author =
      more.says["creator"] |> claim() |> then(&if(&1 && named?(&1) && String.contains?(everything, plain(&1)), do: &1))

    dates =
      for k <- ["modified", "created"],
          d = date(more.says[k]),
          said?(d, start <> " " <> plain(name)),
          do: Date.to_iso8601(d)

    %{
      key: key,
      name: name,
      title: title,
      pages: more.pages,
      date: List.first(dates),
      author: author,
      text: text,
      read: more.read
    }
  end

  defp plain(text), do: text |> String.downcase() |> String.replace(~r/[\s_]+/u, " ")
  defp claim(nil), do: nil
  defp claim(text), do: text |> tidy() |> String.trim() |> then(&if(String.length(&1) in 4..200, do: &1))

  # "Jane Smith", "Department for Transport", "DVSA"; not "User" or "jsmith2"
  defp named?(text), do: text =~ ~r/\A\p{Lu}[\p{L}'’.&-]*( [\p{L}'’.&-]+)+\z/u or text =~ ~r/\A\p{Lu}{4,}\z/u

  defp heading(text), do: with([_, title] <- Regex.run(~r/\A\s*# +(.{4,200})/u, text), do: title, else: (_ -> nil))

  defp date(<<d::binary-10, _::binary>>), do: with({:ok, d} <- Date.from_iso8601(d), do: d, else: (_ -> nil))
  defp date(_), do: nil

  # the day is written at the beginning of the paper, or in its name
  defp said?(d, text) do
    [day, month, year] = for f <- ["%-d", "%B", "%Y"], do: d |> Calendar.strftime(f) |> String.downcase()

    text =~ ~r/(?<!\d)#{day}(st|nd|rd|th)? #{month},? #{year}|#{month} #{day}(st|nd|rd|th)?,? #{year}/ or
      Enum.any?(["%Y-%m-%d", "%d/%m/%Y", "%Y%m%d", "%d.%m.%Y"], &String.contains?(text, Calendar.strftime(d, &1)))
  end

  defp words(name), do: name |> Path.rootname() |> String.replace(~r/[_\s]+/u, " ") |> String.trim()

  # a name as it is shown and kept: valid text, on one line
  defp clean(name), do: name |> String.replace_invalid() |> String.replace(~r/[\x00-\x1F\x7F]/, "?")

  # 1, 2, 3, 7 as "1 to 3, 7"
  defp runs(ns) do
    ns
    |> Enum.chunk_while(
      [],
      fn
        n, [] -> {:cont, [n]}
        n, [m | _] = run when n == m + 1 -> {:cont, [n | run]}
        n, run -> {:cont, run, [n]}
      end,
      &{:cont, &1, []}
    )
    |> Enum.map_join(", ", fn
      [n] -> "#{n}"
      run -> "#{List.last(run)} to #{hd(run)}"
    end)
  end
end
