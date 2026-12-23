defmodule Graphboard.FolderTest do
  use Graphboard.Case, async: true
  alias Graphboard.Source
  alias Graphboard.Source.Folder.Outside

  setup %{n: n} do
    dir = Path.join(System.tmp_dir!(), "graphboard-papers-#{n}")
    File.mkdir_p!(Path.join(dir, "papers"))
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: Path.join(dir, "papers"), beside: dir}
  end

  defp put(dir, name, bytes) do
    path = Path.join(dir, name)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
  end

  defp read(dir), do: Source.Folder.read([dir, "office"])
  defp paper(d, key), do: Enum.find(d["nodes"], &(&1["type"] == "Paper" and &1["key"] == key))
  defp said(d, key), do: Enum.find(d["documents"], &(&1["uri"] == key))["text"]
  defp why(d, key), do: paper(d, key)["props"]["read"]

  # a PDF with a page for each text, and what is put into its trailer
  defp pdf(pages, trailer \\ "") do
    n = length(pages)
    kids = Enum.map_join(0..(n - 1), " ", &"#{4 + 2 * &1} 0 R")

    page = fn {text, i} ->
      draw = if text == "", do: "", else: "BT /F 12 Tf 50 700 Td (#{text}) Tj ET"

      [
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] /Contents #{5 + 2 * i} 0 R /Resources << /Font << /F 3 0 R >> >> >>",
        "<< /Length #{byte_size(draw)} >>\nstream\n#{draw}\nendstream"
      ]
    end

    objects =
      [
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Count #{n} /Kids [#{kids}] >>",
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
      ] ++ (pages |> Enum.with_index() |> Enum.flat_map(page))

    {body, places} =
      objects
      |> Enum.with_index(1)
      |> Enum.reduce({"%PDF-1.4\n", []}, fn {o, i}, {body, places} ->
        {body <> "#{i} 0 obj\n#{o}\nendobj\n", [byte_size(body) | places]}
      end)

    table = for at <- Enum.reverse(places), do: String.pad_leading("#{at}", 10, "0") <> " 00000 n \n"
    size = length(objects) + 1

    "#{body}xref\n0 #{size}\n0000000000 65535 f \n#{table}trailer\n<< /Size #{size} /Root 1 0 R #{trailer} >>\nstartxref\n#{byte_size(body)}\n%%EOF\n"
  end

  @w ~s(xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main")

  # a Word file with this body, and other parts by name
  defp docx(body, parts \\ []) do
    parts = [{"word/document.xml", "<w:document #{@w}><w:body>#{body}</w:body></w:document>"} | parts]
    {:ok, {_, bytes}} = :zip.create(~c"x.docx", for({k, v} <- parts, do: {to_charlist(k), v}), [:memory])
    bytes
  end

  defp p(text, style \\ nil),
    do: ~s(<w:p>#{style && ~s(<w:pPr><w:pStyle w:val="#{style}"/></w:pPr>)}<w:r><w:t>#{text}</w:t></w:r></w:p>)

  @styles ~s(<w:styles #{@w}><w:style w:styleId="H1"><w:name w:val="heading 1"/></w:style><w:style w:styleId="Own"><w:basedOn w:val="H1"/></w:style></w:styles>)

  test "each kind is read, and lies in its folder", %{dir: dir} do
    put(dir, "a.pdf", pdf(["Rent is due", "on Friday"]))
    put(dir, "sub/b.docx", docx(p("Leave is 25 days")))
    put(dir, "sub/c.txt", "Tea at four")
    put(dir, "d.md", "# Parking\n\nAsk the porter")
    put(dir, "e.txt", <<"caf", 0xE9, " ", 0x93, "x", 0x94>>)
    put(dir, "f.txt", <<0xFF, 0xFE>> <> :unicode.characters_to_binary("naïve", :utf8, {:utf16, :little}))
    put(dir, ".hidden.txt", "x")
    put(dir, "~$b.docx", "x")
    d = read(dir)

    assert said(d, "office/a.pdf") =~ ~r/Rent is due\s*\f\s*on Friday/

    assert %{"title" => nil, "pages" => 2, "read" => "whole"} =
             Map.put_new(paper(d, "office/a.pdf")["props"], "title", nil)

    assert said(d, "office/sub/b.docx") == "Leave is 25 days"
    assert said(d, "office/sub/c.txt") == "Tea at four"
    assert paper(d, "office/d.md")["props"]["title"] == "Parking"
    assert said(d, "office/e.txt") == "café “x”"
    assert said(d, "office/f.txt") == "naïve"
    assert length(d["documents"]) == 6
    assert hd(d["say"]) == "6 papers read, 0 read in part, 0 not read"

    ends = for e <- d["edges"], do: {List.last(e["source"]), e["relation"], List.last(e["target"])}
    assert {"office/sub/c.txt", "part_of", "office/sub/"} in ends
    assert {"office/sub/", "part_of", "office/"} in ends
  end

  test "Word: headings, tables, notes, and what was deleted", %{dir: dir} do
    clause =
      "The Supplier shall do all that is asked of it in good time and with care, and shall say so when it cannot, without delay"

    body =
      p("Leave", "H1") <>
        p("Sick pay", "Own") <>
        p(clause, "H1") <>
        p("and the other party;", "H1") <>
        ~s(<w:tbl><w:tr><w:tc>#{p("Grade")}</w:tc><w:tc>#{p("Days")}</w:tc></w:tr><w:tr><w:tc>#{p("A")}</w:tc><w:tc>#{p("25")}</w:tc></w:tr></w:tbl>) <>
        ~s(<w:p><w:r><w:t>one</w:t></w:r><w:r><w:t xml:space="preserve"> </w:t></w:r><w:r><w:t>two</w:t></w:r><w:r><w:footnoteReference w:id="2"/></w:r></w:p>) <>
        ~s(<w:p><w:del><w:r><w:delText>gone</w:delText></w:r></w:del><w:moveFrom><w:r><w:t>moved</w:t></w:r></w:moveFrom><w:r><w:t>kept</w:t></w:r></w:p>)

    notes = ~s(<w:footnotes #{@w}><w:footnote w:id="2">#{p("see the annex")}</w:footnote></w:footnotes>)
    put(dir, "a.docx", docx(body, [{"word/styles.xml", @styles}, {"word/footnotes.xml", notes}]))
    text = dir |> read() |> said("office/a.docx")

    assert text =~ "# Leave\n\n# Sick pay\n\n#{clause}\n\nand the other party;"
    assert text =~ "Grade | Days\n" and text =~ "A | 25"
    assert text =~ ~r/one two ?\[see the annex\]/
    assert text =~ "kept"
    refute text =~ "gone" or text =~ "moved"
  end

  test "Word: where nothing has the style of a heading, a short bold line is one", %{dir: dir} do
    bold = fn text -> "<w:p><w:r><w:rPr><w:b/></w:rPr><w:t>#{text}</w:t></w:r></w:p>" end
    put(dir, "a.docx", docx(bold.("Leave") <> p("25 days")))
    put(dir, "b.docx", docx(p("Pay", "H1") <> bold.("Leave") <> p("25 days"), [{"word/styles.xml", @styles}]))
    d = read(dir)
    assert said(d, "office/a.docx") == "## Leave\n\n25 days"
    assert said(d, "office/b.docx") == "# Pay\n\nLeave\n\n25 days"
  end

  test "Word: a heading with nothing under it is a line", %{dir: dir} do
    body = p("Handbook", "H1") <> p("Pay", "H1") <> p("Leave", "H1") <> p("25 days") <> p("Notes", "H1")
    put(dir, "a.docx", docx(body, [{"word/styles.xml", @styles}]))
    assert dir |> read() |> said("office/a.docx") == "# Handbook\n\nPay\n\n# Leave\n\n25 days\n\nNotes"
  end

  test "what a file says of itself counts only where its text says the same", %{dir: dir} do
    core = fn title, who, day ->
      {"docProps/core.xml",
       ~s(<c xmlns:dc="d" xmlns:t="t"><dc:title>#{title}</dc:title><dc:creator>#{who}</dc:creator><t:modified>#{day}T09:00:00Z</t:modified></c>)}
    end

    text = p("Travel policy") <> p("Kim Lee, 3 May 2024")
    put(dir, "true.docx", docx(text, [core.("Travel Policy", "Kim Lee", "2024-05-03")]))
    put(dir, "false.docx", docx(text, [core.("Template for letters", "Sam Poe", "2025-01-01")]))
    d = read(dir)

    assert %{"title" => "Travel Policy", "date" => "2024-05-03"} = paper(d, "office/true.docx")["props"]
    assert paper(d, "office/false.docx")["props"] == %{"read" => "whole"}
    assert [%{"key" => "Kim Lee", "status" => "provisional"}] = Enum.filter(d["nodes"], &(&1["type"] == "Author"))

    assert [%{"source" => ["Paper", "office/true.docx"], "status" => "provisional"}] =
             Enum.filter(d["edges"], &(&1["relation"] == "written_by"))
  end

  test "what cannot be read is there, with the reason", %{dir: dir, beside: beside} do
    whole = pdf(["Rent is due"])
    id = String.duplicate("00", 16)
    lock = String.duplicate("41", 32)

    locked =
      pdf(["Rent"], "/ID [<#{id}> <#{id}>] /Encrypt << /Filter /Standard /V 1 /R 2 /P -4 /O <#{lock}> /U <#{lock}> >>")

    entity =
      ~s(<!DOCTYPE x [<!ENTITY e SYSTEM "file://#{beside}/secret">]><w:document #{@w}><w:body>#{p("&e;")}</w:body></w:document>)

    put(beside, "secret", "the secret")
    {:ok, {_, entities}} = :zip.create(~c"x", [{~c"word/document.xml", entity}], [:memory])

    put(dir, "broken.pdf", "%PDF-1.4\n" <> String.duplicate("junk ", 50))
    put(dir, "broken.docx", binary_part(docx(p("x")), 0, 60))
    put(dir, "not.docx", "words")
    put(dir, "locked.pdf", locked)
    put(dir, "locked.docx", <<0xD0, 0xCF, 0x11, 0xE0, 0, 0, 0, 0>>)
    put(dir, "scan.pdf", pdf(["", ""]))
    put(dir, "part.pdf", pdf(["Rent is due", "", ""]))
    put(dir, "entity.docx", entities)
    put(dir, "empty.txt", "")
    put(dir, "bytes.txt", <<1, 0, 2, 0>>)
    put(dir, "sheet.xlsx", "x")
    put(dir, "good.pdf", whole)
    File.ln_s!(Path.join(beside, "secret"), Path.join(dir, "link.txt"))
    File.ln_s!(beside, Path.join(dir, "out"))
    d = read(dir)

    for {name, why} <- [
          {"broken.pdf", "not read: it is broken, or not a PDF"},
          {"broken.docx", "not read: it is broken, or not a Word file"},
          {"not.docx", "not read: it is broken, or not a Word file"},
          {"locked.pdf", "not read: it is locked with a password"},
          {"locked.docx", "not read: it is locked with a password, or an old Word file under a new name"},
          {"scan.pdf", "not read: its pages are pictures without text (scanned)"},
          {"part.pdf", "in part: no text on page 2 to 3 of 3"},
          {"empty.txt", "not read: it is empty"},
          {"bytes.txt", "not read: it is not text"},
          {"sheet.xlsx", "not read: it is a spreadsheet"},
          {"link.txt", "not read: it is a link to somewhere else"},
          {"out", "not read: it is a link to somewhere else"},
          {"good.pdf", "whole"}
        ],
        do: assert({name, why(d, "office/" <> name)} == {name, why})

    assert why(d, "office/entity.docx") =~ "not read: the XML in it is not as Word writes it"
    refute inspect(d) =~ "the secret"
    assert said(d, "office/scan.pdf") =~ "was not read: its pages are pictures"
    assert Enum.any?(d["say"], &(&1 == "office/locked.pdf: not read: it is locked with a password"))
  end

  test "a small file that unpacks to a large one is given up", %{dir: dir} do
    bomb = docx(p(String.duplicate("a", 60_000_000)))
    assert byte_size(bomb) < 500_000
    put(dir, "bomb.docx", bomb)
    assert dir |> read() |> why("office/bomb.docx") == "not read: there is more than 51 MB in it once unpacked"
  end

  test "a name is only a name", %{dir: dir, beside: beside} do
    names = ["-v.pdf", "$(touch #{Path.basename(beside)}).pdf", "`id`; \"'x.pdf", "a\nb.pdf"]
    for name <- names, do: put(dir, name, pdf(["Rent is due"]))
    path = :filename.join(String.to_charlist(dir), <<"caf", 0xE9, ".txt">>)
    :ok = :file.write_file(path, "Tea at four")
    d = read(dir)

    keys = ["office/-v.pdf", "office/$(touch #{Path.basename(beside)}).pdf", "office/`id`; \"'x.pdf", "office/a?b.pdf"]
    for key <- keys, do: assert(said(d, key) =~ "Rent is due")
    assert said(d, "office/caf\uFFFD.txt") == "Tea at four"
    assert length(d["documents"]) == 5
    refute File.exists?(Path.basename(beside))
  end

  test "a reader has its time, its room and nothing of ours", %{dir: dir} do
    put(dir, "in", "x")
    before = System.monotonic_time(:millisecond)
    assert Outside.run(dir, [], ["sleep", "30"], 1) == {:error, "reading it took longer than 1 s"}
    assert System.monotonic_time(:millisecond) - before < 10_000

    assert {:error, "there is more than 51 MB" <> _} =
             Outside.run(dir, [], ["dd", "if=/dev/zero", "bs=1000000", "count=60"])

    assert {:ok, env} = Outside.run(dir, [], ["env"])
    assert env =~ "PATH=" and not (env =~ "GRAPHBOARD")
    assert_raise RuntimeError, ~r/no-such-reader is needed/, fn -> Outside.run(dir, [], ["no-such-reader"]) end
  end

  test "an empty folder, or none, changes nothing", %{dir: dir} do
    assert_raise RuntimeError, ~r/the graph is left as it was/, fn -> read(dir) end
    assert_raise RuntimeError, ~r/cannot be read/, fn -> read(dir <> "-not-there") end
  end

  test "loaded again: nothing new, what changed is taken in, what went is forgotten; and where a passage stands", c do
    %{dir: dir, ann: ann, board: board} = c
    name = "anns#{c.n}"
    url = "http://127.0.0.1:#{System.get_env("GRAPHBOARD_PORT", "8120")}"
    run = fn -> load(url, ann["key"], name, dir) end

    recall = fn q ->
      {:ok, %{"passages" => found}} = Graph.recall(ann["id"], q, boards: [name])
      found
    end

    page = fn topic -> "#{topic} " <> String.duplicate("and so on it goes for a while ", 3) end

    put(dir, "a.pdf", pdf([page.("Rent"), page.("Zebras")]))
    put(dir, "b.docx", docx(p("Leave", "H1") <> p("Walruses rest"), [{"word/styles.xml", @styles}]))
    put(dir, "c.txt", "Tea at four")
    assert run.() =~ "3 documents new or changed"
    assert run.() =~ "0 things, 0 links, 0 documents new or changed"

    assert [%{"uri" => "office/a.pdf", "place" => "page 2"} | _] = recall.("zebras")
    assert [%{"uri" => "office/b.docx", "place" => "Leave"} | _] = recall.("walruses")

    {:ok, %{"text" => view}} = Graph.view(ann["id"], "about", %{"text" => "what is in a.pdf?"})
    assert view =~ "(office/a.pdf, page 1)" and view =~ "(office/a.pdf, page 2)"

    put(dir, "c.txt", "Coffee at five")
    File.rm!(Path.join(dir, "a.pdf"))
    again = run.()
    assert again =~ "1 documents new or changed"
    assert again =~ "gone, and forgotten: office/a.pdf"
    assert [%{"text" => "Coffee at five"} | _] = recall.("coffee")
    assert Enum.all?(recall.("tea four"), &(not (&1["text"] =~ "Tea at four")))
    assert Enum.all?(recall.("zebras"), &(&1["uri"] != "office/a.pdf"))
    assert id(ann, board, "office/a.pdf") == nil
    assert id(ann, board, "office/b.docx")
  end

  # `main` takes the key and the board from the environment, which other tests share
  defp load(url, key, board, dir) do
    elixir = System.find_executable("elixir")
    paths = Enum.flat_map(:code.get_path(), &["-pa", to_string(&1)])
    call = ~s|Graphboard.Load.main(System.argv())|
    env = [{"GRAPHBOARD_KEY", key}, {"GRAPHBOARD_BOARD", board}]

    {said, status} =
      System.cmd(elixir, paths ++ ["-e", call, "--", url, "folder", dir, "office"], env: env, stderr_to_stdout: true)

    assert status == 0, said
    said
  end
end
