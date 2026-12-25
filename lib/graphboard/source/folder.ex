defmodule Graphboard.Source.Folder do
  @moduledoc """
  A folder of papers: PDF, Word (.docx), PowerPoint (.pptx), plain text and Markdown, saved web pages (.html), saved mails (.eml) and mailboxes
  (.mbox), spreadsheets (.csv, .tsv, .xlsx, .ods), calendars (.ics) and contacts (.vcf). No model, and nothing is changed in the folder. Each
  file is a `Paper`, part of its `Folder`; its key is where it lies, beginning with the name that the folder is given here.
  The tables of a spreadsheet and their rows are things too (`Graphboard.Source.Folder.Table`): at most `GRAPHBOARD_ROWS` of a table, 5,000
  when it is not set.

  A mail (`Graphboard.Source.Folder.Mail`) is a `Paper` that is `written_by` whoever its From names and `sent_to` those of To, Cc and
  Bcc. Each is an `Author`, known by the address. That is stated by the mail, so it is `confirmed`; it does not say that it is true. Each mail
  of a mailbox is a `Paper`, part of the mailbox, and a mail `refers_to` the one it answers when both are in the folder.

  An event of a calendar is an `Event` (`Graphboard.Source.Folder.Calendar`), a card of contacts an `Author`
  (`Graphboard.Source.Folder.Contacts`). A Markdown note `refers_to` the files it links to (`Graphboard.Source.Folder.Notes`).

  What a file says of itself (title, who made it, when) is often wrong: a template's title, the name of whoever typed it. It is
  used only where the paper's own text says the same, and who made it is `provisional` even then. A file that cannot be read, or
  only in part, is there too, with the reason in `read`, and in words that a question finds.
  """
  @behaviour Graphboard.Source
  alias Graphboard.Source.Folder.Calendar, as: Events
  alias Graphboard.Source.Folder.{Contacts, Html, Mail, Mbox, Notes, Outside, Sheet, Slides, Table, Word}

  @most_mb 100
  @most_text_mb 3
  # of a calendar, whose events each have a text of their own
  @most_events_mb 30
  @rows 5_000

  # what a system or a program puts beside the papers
  @not_papers ~r/\A(\.|~\$|Thumbs\.db\z|desktop\.ini\z)/i

  @other %{
    ".doc" => "an old Word file: save it as .docx",
    ".xls" => "an old spreadsheet: save it as .xlsx",
    ".xlsb" => "a spreadsheet of a kind that is not read: save it as .xlsx",
    ".ppt" => "an old presentation: save it as .pptx",
    ".odt" => "an OpenDocument text: save it as .docx",
    ".odp" => "an OpenDocument presentation: save it as .pptx",
    ".msg" => "a mail as Outlook keeps it: save it as .eml",
    ".jpg" => "a picture",
    ".jpeg" => "a picture",
    ".png" => "a picture",
    ".tif" => "a picture",
    ".tiff" => "a picture"
  }

  @impl true
  def about, do: "A folder of papers: PDF, Word, slides, text, web pages, mails, spreadsheets, calendars and contacts."

  @impl true
  def args, do: "DIR NAME"

  @impl true
  def board, do: "papers"

  @impl true
  def read(args), do: args |> read(nil) |> elem(0)

  # a change of what is in a file, its name or its place changes one of these, whatever date it is given
  @impl true
  def look([dir, name]) do
    {files, folders} = walk(dir, name <> "/")
    {for({path, key, type, size} <- files, do: {key, type, size, stamp(path)}), folders}
  end

  defp stamp(path) do
    case File.lstat(path, time: :posix) do
      # these are whole seconds, so a file of this very second may still become another without a sign: it is looked at again when it is older
      {:ok, s} ->
        {s.mtime, s.ctime, s.inode, with(now = System.os_time(:second), true <- abs(now - s.ctime) <= 1, do: now)}

      {:error, why} ->
        why
    end
  end

  @impl true
  def read([dir, name], kept) do
    if String.contains?(name, "/"), do: raise("the name of the folder has no / in it")
    {files, folders} = walk(dir, name <> "/")
    # as when a disk is not there: it is not what somebody would want forgotten
    if files == [], do: raise("there is nothing in #{dir}; the graph is left as it was")
    walls = Outside.walls()

    # the stamp is of before it is read: what changes while it is read is read again
    files = for {path, _, _, size} = file <- files, do: {file, {size, stamp(path)}}

    papers =
      files
      |> Task.async_stream(
        fn {{_, key, _, _} = file, stamp} ->
          with %{^key => {^stamp, paper}} <- kept, do: paper, else: (_ -> paper(file, walls))
        end,
        max_concurrency: min(System.schedulers_online(), 4),
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, paper} -> paper end)

    # the files, and then what is in them that is a paper of its own
    all = Enum.flat_map(papers, &[&1 | &1.parts])

    {contacts, contact_links, contact_people} =
      Contacts.stated(for(p <- papers, c <- p.cards, do: {p.key, c}), name <> "/")

    tables = Enum.flat_map(papers, & &1.tables)
    stated = for p <- papers, t <- p.tables, do: Table.stated(t, p)

    data = %{
      "origin" => "folder",
      "under" => name <> "/",
      "nodes" =>
        for(f <- folders, do: %{"type" => "Folder", "key" => f, "name" => f}) ++
          Enum.map(all, &thing/1) ++
          for(
            %{author: a} when a != nil <- all,
            do: %{"type" => "Author", "key" => a, "name" => a, "status" => "provisional"}
          ) ++
          contacts ++
          correspondents(Enum.flat_map(all, &(&1.people ++ &1.others)) ++ contact_people) ++
          Enum.flat_map(all, & &1.things) ++ Enum.flat_map(stated, &elem(&1, 0)),
      "edges" =>
        for(f <- folders, f != name <> "/", do: link(["Folder", f], "part_of", ["Folder", above(f)])) ++
          for(p <- papers, do: link(["Paper", p.key], "part_of", ["Folder", above(p.key)])) ++
          for(p <- papers, m <- p.parts, do: link(["Paper", m.key], "part_of", ["Paper", p.key])) ++
          for(
            %{author: a} = p when a != nil <- all,
            do: ["Paper", p.key] |> link("written_by", ["Author", a]) |> Map.put("status", "provisional")
          ) ++
          sent(all) ++
          answers(all) ++
          noted(papers) ++
          contact_links ++
          Enum.flat_map(all, & &1.links) ++ Enum.flat_map(stated, &elem(&1, 1)) ++ Table.between(tables),
      "documents" => Enum.map(all, &document/1) ++ Enum.flat_map(all, & &1.documents) ++ Enum.map(stated, &elem(&1, 2)),
      "say" => say(all, walls)
    }

    {data, for({{{_, key, _, _}, stamp}, paper} <- Enum.zip(files, papers), into: %{}, do: {key, {stamp, paper}})}
  end

  defp link(a, relation, b), do: %{"source" => a, "relation" => relation, "target" => b}
  defp above(key), do: String.replace(key, ~r{[^/]+/?\z}, "")

  # of mails, events and cards: each address once, called as a card calls it, or else by the name that is most often written
  # with it, when that is a name
  defp correspondents(people) do
    people
    |> Enum.filter(& &1.address)
    |> Enum.group_by(& &1.address)
    |> Enum.sort()
    |> Enum.map(fn {address, seen} ->
      cards = Enum.filter(seen, & &1[:card?])

      names =
        if cards != [],
          do: Enum.map(cards, & &1.name),
          else: for(%{name: n} <- seen, n && (named?(n) or family_first?(n)), do: n)

      name =
        names
        |> Enum.frequencies()
        |> Enum.min_by(fn {name, times} -> {-times, name} end, fn -> {address, 0} end)
        |> elem(0)

      props = %{"labels" => [address]}
      props = if Enum.any?(cards, & &1.organisation?), do: Map.put(props, "kind", "organisation"), else: props
      %{"type" => "Author", "key" => address, "name" => name, "props" => props}
    end)
  end

  # a mail that answers one that is here `refers_to` it: the nearest of those it names
  defp answers(papers) do
    by_id = for %{id: id, key: key} <- Enum.reverse(papers), id != nil, into: %{}, do: {id, key}

    for p <- papers,
        to = Enum.find_value(p.replies, &(by_id[&1] != p.key && by_id[&1])),
        do: ["Paper", p.key] |> link("refers_to", ["Paper", to]) |> Map.put("props", %{"as" => "reply"})
  end

  # the links of notes to the other files of the folder
  defp noted(papers) do
    index = Notes.index(Enum.map(papers, & &1.key))

    for %{wiki: links} = p when links != [] <- papers,
        to <- Notes.resolve(links, p.key, index),
        do: link(["Paper", p.key], "refers_to", ["Paper", to])
  end

  # "Smith, Jane"
  defp family_first?(name), do: name =~ ~r/\A\p{Lu}[\p{L}'’.-]*, \p{Lu}[\p{L}'’. -]*\z/u

  defp sent(papers) do
    for p <- papers, %{address: a, as: as} <- p.people, a != nil, uniq: true do
      if as == "from",
        do: link(["Paper", p.key], "written_by", ["Author", a]),
        else: ["Paper", p.key] |> link("sent_to", ["Author", a]) |> Map.put("props", %{"as" => as})
    end
  end

  defp thing(p) do
    props = for k <- [:title, :pages, :date, :read], v = p[k], into: %{}, do: {to_string(k), v}
    %{"type" => "Paper", "key" => p.key, "name" => p.name, "props" => Map.merge(props, p.props)}
  end

  defp document(p) do
    words = words(p.name)
    title = if p.title in [nil, words], do: words, else: "#{words}: #{p.title}"
    text = p.text || "#{p.key} is in the folder, but was #{p.read}."
    %{"uri" => p.key, "title" => title, "text" => text, "about" => ["Paper", p.key], "said_at" => p.at || p.date}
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
      case found do
        {:ok, text, _} when byte_size(text) > @most_text_mb * 1_000_000 -> too_much()
        {:mail, %{text: text}} when byte_size(text) > @most_text_mb * 1_000_000 -> too_much()
        {:note, text, _, _} when byte_size(text) > @most_text_mb * 1_000_000 -> too_much()
        other -> other
      end

    case found do
      {:ok, text, more} ->
        known(text, Map.merge(%{pages: nil, read: "whole", says: %{}}, more), key, name)

      {:tables, tables} ->
        tables(tables, key, name)

      {:mail, mail} ->
        mail(mail, key, name)

      {:mbox, mails, left} ->
        mailbox(mails, left, key, name)

      {:note, text, front, links} ->
        note(text, front, links, key, name)

      {:calendar, found, left} ->
        events = Events.stated(found, key)

        if Enum.sum_by(events.documents, &byte_size(&1["text"])) > @most_events_mb * 1_000_000,
          do: unread(key, name, "there are more than #{@most_events_mb} MB of text in it"),
          else: %{
            unread(key, name, "")
            | text: events.text,
              read: whole(left),
              things: events.things,
              links: events.links,
              documents: events.documents,
              others: events.people
          }

      {:cards, cards, left} ->
        text = Contacts.text(cards)

        if byte_size(text) > @most_text_mb * 1_000_000,
          do: unread(key, name, "there are more than #{@most_text_mb} MB of text in it"),
          else: %{unread(key, name, "") | text: text, read: whole(left), cards: cards}

      {:error, why} ->
        unread(key, name, why)
    end
  end

  defp too_much, do: {:error, "there are more than #{@most_text_mb} MB of text in it"}

  defp whole([]), do: "whole"
  defp whole(left), do: "in part: #{Enum.join(left, "; ")}"

  # each mail is a paper of its own, known by its Message-ID, or else by its place in the file
  defp mailbox(mails, left, key, name) do
    {parts, _} =
      mails
      |> Enum.with_index(1)
      |> Enum.map_reduce(%{}, fn {found, n}, seen ->
        own =
          with {:mail, %{id: id}} when id != nil <- found,
               do: id |> String.slice(1..-2//1) |> String.replace("/", "%2F") |> String.slice(0, 200),
               else: (_ -> "mail #{n}")

        times = Map.get(seen, own, 0) + 1
        part = "#{key}##{own}#{if times > 1, do: " (#{times})"}"
        called = "#{name} ##{n}"

        paper =
          case found do
            {:mail, %{text: text}} when byte_size(text) > @most_text_mb * 1_000_000 ->
              unread(part, called, "there are more than #{@most_text_mb} MB of text in it")

            {:mail, m} ->
              mail(m, part, called)

            {:error, why} ->
              unread(part, called, why)
          end

        {%{paper | words: words(name)}, Map.put(seen, own, times)}
      end)

    %{
      unread(key, name, "")
      | text: "A mailbox of #{length(parts)} mails. Each is a paper of its own.",
        read: whole(left),
        parts: parts
    }
  end

  defp note(text, front, {links, more}, key, name) do
    left = front.left ++ more
    paper = known(text, %{pages: nil, read: whole(left), says: front.says, heading: heading(front.body)}, key, name)

    %{
      paper
      | wiki: links,
        props: %{"tags" => if(front.tags != [], do: front.tags), "fields" => if(front.fields != %{}, do: front.fields)}
    }
  end

  # what a mail says of itself is the mail: its subject, its day and who it is from and to are taken as they are
  defp mail(m, key, name) do
    read = whole(m.left)
    people = Enum.map(m.from, &Map.put(&1, :as, "from")) ++ m.to

    %{
      unread(key, name, "")
      | title: m.subject,
        date: m.day,
        at: m.at,
        text: m.text,
        read: read,
        people: people,
        id: m.id,
        replies: m.replies
    }
  end

  defp unread(key, name, why),
    do: %{
      key: key,
      name: name,
      words: words(name),
      title: nil,
      pages: nil,
      date: nil,
      at: nil,
      author: nil,
      people: [],
      text: nil,
      tables: [],
      read: "not read: " <> why,
      # a mail's own id and what it answers, a note's links and what else it says, the mails of a mailbox, cards of contacts,
      # and what else a file states: things, links, documents, and people in them
      id: nil,
      replies: [],
      wiki: [],
      props: %{},
      parts: [],
      cards: [],
      things: [],
      links: [],
      documents: [],
      others: []
    }

  # a spreadsheet: its own text says what is in it, and each table has a document
  defp tables(tables, key, name) do
    words = words(name)
    most = most_rows()

    tables =
      for {sheet, rows} <- tables, rows != [] do
        # what Excel calls a sheet that nobody named says less than the file's name
        called =
          if sheet == nil or (sheet =~ ~r/\ASheet ?\d+\z/i and length(tables) == 1), do: words, else: clean(sheet)

        Table.new("#{key}##{called}", called, rows, most)
      end

    left =
      for %{left: n} = t when n > 0 <- tables,
          do: "the first #{length(t.rows)} of #{length(t.rows) + n} rows of #{t.name}"

    text = Enum.map_join(tables, "\n", &"#{&1.name}: #{length(&1.rows)} rows of #{Enum.join(&1.columns, ", ")}.")

    cond do
      tables == [] ->
        unread(key, name, "there is nothing in its cells")

      Enum.any?(
        tables,
        &(&1 |> Table.stated(%{key: key, words: words}) |> elem(2) |> Map.get("text") |> byte_size() >
              @most_text_mb * 1_000_000)
      ) ->
        unread(key, name, "there are more than #{@most_text_mb} MB of text in it")

      true ->
        read = if left == [], do: "whole", else: "in part: #{Enum.join(left, ", ")}"
        %{unread(key, name, "") | text: text, read: read, tables: tables}
    end
  end

  defp most_rows do
    case Integer.parse(System.get_env("GRAPHBOARD_ROWS", "")) do
      {n, ""} when n > 0 -> n
      _ -> @rows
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
    part = part(dir, walls)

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

  defp kind(".xlsx", dir, walls) do
    part = part(dir, walls)

    case start(dir) do
      <<0x50, 0x4B, _::binary>> ->
        with {:ok, tables} <- within(fn -> Sheet.excel(part) end),
             do: {:tables, for({name, rows} <- tables, do: {name, clear(rows)})}

      <<0xD0, 0xCF, _::binary>> ->
        {:error, "it is locked with a password, or an old Excel file under a new name"}

      _ ->
        {:error, "it is broken, or not an Excel file"}
    end
  end

  defp kind(".eml", dir, _), do: within(fn -> dir |> Path.join("in") |> File.read!() |> Mail.read() end)

  defp kind(ext, dir, _) when ext in [".mbox", ".mbx"],
    do: within(fn -> dir |> Path.join("in") |> File.read!() |> Mbox.read() end)

  defp kind(".ics", dir, _) do
    within(fn ->
      with {:ok, events, left} <- dir |> Path.join("in") |> File.read!() |> Events.read() do
        # its own key is put in front by who knows it
        if events == [], do: {:error, "there is no event in it"}, else: {:calendar, events, left}
      end
    end)
  end

  defp kind(".vcf", dir, _) do
    within(fn ->
      with {:ok, cards, left} <- dir |> Path.join("in") |> File.read!() |> Contacts.read(), do: {:cards, cards, left}
    end)
  end

  defp kind(".ods", dir, walls) do
    part = part(dir, walls)

    with <<0x50, 0x4B, _::binary>> <- start(dir),
         {:ok, manifest} <- part.("META-INF/manifest.xml"),
         false <- is_binary(manifest) and String.contains?(manifest, "encryption-data"),
         {:ok, content} when content not in [nil, ""] <- part.("content.xml"),
         {:ok, tables} <- within(fn -> Sheet.open_document(content) end) do
      {:tables, for({name, rows} <- tables, do: {name, clear(rows)})}
    else
      true -> {:error, "it is locked with a password"}
      {:error, why} -> {:error, why}
      _ -> {:error, "it is broken, or not an OpenDocument spreadsheet"}
    end
  end

  defp kind(".pptx", dir, walls) do
    part = part(dir, walls)

    case start(dir) do
      <<0x50, 0x4B, _::binary>> ->
        within(fn ->
          with {:ok, text, title, left} <- Slides.read(part),
               {:ok, core} <- part.("docProps/core.xml") do
            {:ok, tidy(text), %{says: Word.says(core), read: whole(left), heading: title}}
          end
        end)

      <<0xD0, 0xCF, _::binary>> ->
        {:error, "it is locked with a password, or an old PowerPoint file under a new name"}

      _ ->
        {:error, "it is broken, or not a PowerPoint file"}
    end
  end

  defp kind(ext, dir, _) when ext in [".html", ".htm"],
    do: within(fn -> dir |> Path.join("in") |> File.read!() |> page() end)

  defp kind(ext, dir, _) when ext in [".md", ".markdown"] do
    with {:ok, text, _} <- kind(".txt", dir, []),
         do: within(fn -> with front = Notes.front(text), do: {:note, text, front, Notes.links(front.body)} end)
  end

  defp kind(ext, dir, _) when ext in [".csv", ".tsv"] do
    case dir |> Path.join("in") |> File.read!() |> decode() do
      nil ->
        {:error, "it is not text"}

      text ->
        with {:ok, rows} <- within(fn -> text |> tidy() |> Sheet.values(if(ext == ".tsv", do: "\t")) end),
             do: {:tables, [{nil, rows}]}
    end
  end

  defp kind(".txt", dir, _) do
    text = dir |> Path.join("in") |> File.read!() |> decode()

    cond do
      text == nil -> {:error, "it is not text"}
      text =~ ~r/[\p{L}\p{N}]/u -> {:ok, tidy(text), %{}}
      true -> {:error, "there is no text in it"}
    end
  end

  defp kind(ext, _, _), do: {:error, "it is #{@other[ext] || "of a kind that is not read"}"}

  # one member of a zip archive, nil where there is none
  defp part(dir, walls) do
    fn name ->
      case Outside.run(dir, walls, ["unzip", "-p", "in", name]) do
        {:error, {_, _}} -> {:ok, nil}
        other -> other
      end
    end
  end

  # the character sets that `decode/1` reads
  @sets ~w(utf-8 utf8 us-ascii ascii iso-8859-1 windows-1252 cp1252 utf-16)

  defp page(bytes) do
    head = binary_part(bytes, 0, min(byte_size(bytes), 4_096))

    said =
      with [_, set] <- Regex.run(~r/<meta\s[^<>]{0,300}?charset\s*=\s*["']?([A-Za-z0-9_-]{2,30})/i, head),
           do: String.downcase(set),
           else: (_ -> nil)

    cond do
      said != nil and said not in @sets and not String.printable?(bytes) ->
        {:error, "its text in #{said} is not read"}

      text = decode(bytes) ->
        page = text |> tidy() |> Html.page()

        links =
          if page.links == [], do: "", else: "\n\nLinks out:\n" <> Enum.map_join(page.links, "\n", &"- #{&1}")

        left = if page.more > 0, do: ["only the first #{length(page.links)} of its links are told"], else: []
        # its title, where its words have it, or else its first heading
        heading = Enum.find([page.title, page.heading], &(&1 && String.contains?(plain(page.text), plain(&1))))

        if page.text =~ ~r/[\p{L}\p{N}]/u,
          do: {:ok, tidy(page.text <> links), %{says: %{}, read: whole(left), heading: heading}},
          else: {:error, "there is no text in it: it may be made by a program that runs in a browser"}

      true ->
        {:error, "it is not text"}
    end
  end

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

  # no marks that Postgres does not take
  defp clear(rows),
    do: for({n, cells} <- rows, do: {n, Map.new(cells, fn {i, v} -> {i, if(is_binary(v), do: tidy(v), else: v)} end)})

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
      more.says["title"] |> claim() |> then(&if(&1 && String.contains?(start, plain(&1)), do: &1)) || more[:heading] ||
        heading(text)

    author =
      more.says["creator"] |> claim() |> then(&if(&1 && named?(&1) && String.contains?(everything, plain(&1)), do: &1))

    dates =
      for k <- ["modified", "created"],
          d = date(more.says[k]),
          said?(d, start <> " " <> plain(name)),
          do: Date.to_iso8601(d)

    %{
      unread(key, name, "")
      | title: title,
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
