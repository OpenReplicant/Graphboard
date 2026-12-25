defmodule Graphboard.FilesTest do
  use Graphboard.Case, async: true
  alias Graphboard.{Load, Source, Watch}
  alias Graphboard.Source.Folder.{Calendar, Html, Lines, Notes}

  setup %{n: n} do
    dir = Path.join(System.tmp_dir!(), "graphboard-files-#{n}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  defp put(dir, name, bytes) do
    path = Path.join(dir, name)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
  end

  defp read(dir), do: Source.Folder.read([dir, "office"])
  defp things(d, type), do: for(%{"type" => ^type} = n <- d["nodes"], do: n)
  defp thing(d, type, key), do: Enum.find(things(d, type), &(&1["key"] == key))
  defp said(d, key), do: Enum.find(d["documents"], &(&1["uri"] == key))["text"]
  defp why(d, key), do: thing(d, "Paper", key)["props"]["read"]

  defp ends(d, relation),
    do: for(%{"relation" => ^relation} = e <- d["edges"], do: {List.last(e["source"]), List.last(e["target"])})

  defp crlf(text), do: String.replace(text, "\n", "\r\n")

  defp zip(parts) do
    {:ok, {_, bytes}} =
      :zip.create(~c"x.zip", for({k, v} <- parts, do: {to_charlist(k), IO.iodata_to_binary(v)}), [:memory])

    bytes
  end

  defp calendar(events), do: crlf("BEGIN:VCALENDAR\nVERSION:2.0\n#{events}END:VCALENDAR\n")

  test "a calendar: times, place, people, and a folded line", %{dir: dir} do
    put(
      dir,
      "a.ics",
      calendar("""
      BEGIN:VTIMEZONE
      TZID:Europe/Paris
      BEGIN:STANDARD
      DTSTART:19701025T030000
      RRULE:FREQ=YEARLY;BYDAY=-1SU;BYMONTH=10
      END:STANDARD
      END:VTIMEZONE
      BEGIN:VEVENT
      UID:one@x.test
      LAST-MODIFIED:20260101T120000Z
      DTSTART;TZID=Europe/Paris:20260105T100000
      DTEND;TZID=Europe/Paris:20260105T110000
      SUMMARY:Budget\\, the second
        round
      LOCATION:Room 4\\; upstairs
      DESCRIPTION:Bring figures.\\nAll of them.
      ORGANIZER;CN="Jane Roe":mailto:Jane@x.test
      ATTENDEE;CN=Bo Li;PARTSTAT=ACCEPTED;ROLE=REQ-PARTICIPANT:MAILTO:bo@x.test
      ATTENDEE;CN=The Porter:urn:uuid:1
      BEGIN:VALARM
      DESCRIPTION:ring
      END:VALARM
      END:VEVENT
      BEGIN:VEVENT
      UID:two
      DTSTART;VALUE=DATE:20260201
      DTEND;VALUE=DATE:20260204
      SUMMARY:Fair
      END:VEVENT
      BEGIN:VTODO
      UID:3
      END:VTODO
      """)
    )

    d = read(dir)

    assert %{"name" => "Budget, the second round (2026-01-05)", "props" => props} =
             thing(d, "Event", "office/a.ics#one@x.test")

    assert props["start"] == "2026-01-05T10:00:00"
    assert props["end"] == "2026-01-05T11:00:00"
    assert props["time_zone"] == "Europe/Paris"
    assert props["location"] == "Room 4; upstairs"

    assert %{"start" => "2026-02-01", "end" => "2026-02-03", "all_day" => "yes"} =
             thing(d, "Event", "office/a.ics#two")["props"]

    assert ends(d, "organised_by") == [{"office/a.ics#one@x.test", "jane@x.test"}]
    assert ends(d, "attended_by") == [{"office/a.ics#one@x.test", "bo@x.test"}]
    assert {"office/a.ics#two", "office/a.ics"} in ends(d, "part_of")
    assert %{"name" => "Bo Li", "props" => %{"labels" => ["bo@x.test"]}} = thing(d, "Author", "bo@x.test")

    assert said(d, "office/a.ics#one@x.test") =~
             "Organiser: Jane Roe <jane@x.test>\nAttendees: Bo Li <bo@x.test> (accepted), The Porter"

    assert said(d, "office/a.ics#one@x.test") =~ "Bring figures.\nAll of them."
    assert said(d, "office/a.ics") == "2 events.\n- Budget, the second round (2026-01-05)\n- Fair (2026-02-01)"
    assert why(d, "office/a.ics") =~ "1 to-dos are not read"
    assert why(d, "office/a.ics") =~ "no address"

    assert Enum.find(d["documents"], &(&1["uri"] == "office/a.ics#one@x.test"))["said_at"] ==
             "2026-01-01T12:00:00+00:00"
  end

  test "a repeating event is told as a rule, with what is left out and changed", %{dir: dir} do
    put(
      dir,
      "a.ics",
      calendar("""
      BEGIN:VEVENT
      UID:r
      DTSTART:20260105T090000Z
      DURATION:PT15M
      RRULE:FREQ=SECONDLY
      EXDATE:20260112T090000Z,20260119T090000Z
      SUMMARY:Stand-up
      END:VEVENT
      BEGIN:VEVENT
      UID:r
      RECURRENCE-ID:20260126T090000Z
      DTSTART:20260127T090000Z
      SUMMARY:Stand-up
      END:VEVENT
      BEGIN:VEVENT
      UID:r
      RECURRENCE-ID:20260202T090000Z
      STATUS:CANCELLED
      END:VEVENT
      """)
    )

    d = read(dir)
    assert [%{"props" => props}] = things(d, "Event")
    assert props["repeats"] == "every second, with no end"
    assert props["rule"] == "FREQ=SECONDLY"
    assert props["except"] == "2026-01-12T09:00:00+00:00, 2026-01-19T09:00:00+00:00"
    assert props["changed"] =~ "the one of 2026-01-26T09:00:00+00:00: moved to 2026-01-27T09:00:00+00:00"
    assert props["changed"] =~ "2026-02-02T09:00:00+00:00: cancelled"
    assert why(d, "office/a.ics") == "whole"

    assert Calendar.in_words("FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,FR;UNTIL=20270101T000000Z") ==
             "every 2 weeks on Monday, Friday, until 2027-01-01T00:00:00+00:00"

    assert Calendar.in_words("FREQ=MONTHLY;BYDAY=-1FR;COUNT=6") == "every month on the last Friday, 6 times"
  end

  test "broken and hostile calendars and cards", %{dir: dir} do
    put(dir, "no.ics", "hello")
    put(dir, "empty.ics", calendar(""))
    put(dir, "deep.ics", calendar(String.duplicate("BEGIN:X\n", 50)))
    put(dir, "long.ics", "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nSUMMARY:" <> String.duplicate("a", 3_000_000))
    put(dir, "endless.ics", "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nSUMMARY:x\r\n" <> String.duplicate(" y\r\n", 500_000))
    put(dir, "bad.ics", calendar("BEGIN:VEVENT\nUID:b\nDTSTART:20261399T990000\nEND:VEVENT\n"))
    put(dir, "no.vcf", "hello")
    put(dir, "nul.vcf", <<0, 1, 2>>)
    d = read(dir)

    assert why(d, "office/no.ics") == "not read: it is broken, or not a calendar"
    assert why(d, "office/empty.ics") == "not read: there is no event in it"
    assert why(d, "office/deep.ics") =~ "deep in one another"
    assert why(d, "office/long.ics") == "not read: there is no event in it"
    assert why(d, "office/endless.ics") == "not read: there is no event in it"
    assert why(d, "office/bad.ics") =~ "the start of some event is missing or not understood"
    assert why(d, "office/no.vcf") =~ "not read: it is broken"
    assert why(d, "office/nul.vcf") == "not read: it is not text"
    assert {:ok, [], ["1 lines of more than 100 KB are not read"]} = Lines.read("X:" <> String.duplicate("a", 200_000))
  end

  test "contacts are the authors that mails know by the address", %{dir: dir} do
    put(
      dir,
      "a.vcf",
      crlf("""
      BEGIN:VCARD
      VERSION:4.0
      FN:Jane Roe
      N:Roe;Jane;;;
      EMAIL;TYPE=home:jr@home.test
      EMAIL;PREF=1;TYPE=work:Jane@x.test
      ORG:Acme Ltd;Sales
      TITLE:Buyer
      TEL;VALUE=uri;TYPE="voice,work":tel:+1-555-0100
      ADR;TYPE=work:;;1 High St\\; rear;Town;;AB1;Land
      PHOTO:data:image/png;base64,AAAA
      NOTE:Likes tea\\, strong.
      END:VCARD
      BEGIN:VCARD
      VERSION:3.0
      N:Li;Bo;;;
      ORG:Beta
      END:VCARD
      BEGIN:VCARD
      VERSION:4.0
      KIND:org
      FN:Acme Ltd
      EMAIL:office@acme.test
      END:VCARD
      """)
    )

    put(dir, "b.eml", "From: jane <jane@x.test>\r\nDate: Mon, 5 Jan 2026 10:00:00 +0000\r\n\r\nHi.")
    d = read(dir)

    assert [%{"name" => "Jane Roe", "props" => %{"labels" => ["jane@x.test"]}}] =
             Enum.filter(things(d, "Author"), &(&1["key"] == "jane@x.test"))

    assert thing(d, "Author", "jr@home.test")["name"] == "Jane Roe"
    assert thing(d, "Author", "office/a.vcf#Bo Li")["name"] == "Bo Li"
    assert thing(d, "Author", "office@acme.test")["props"]["kind"] == "organisation"
    assert {"jane@x.test", "office@acme.test"} in ends(d, "part_of")
    assert {"office/a.vcf#Bo Li", "office/#organisation/beta"} in ends(d, "part_of")
    assert {"office/b.eml", "jane@x.test"} in ends(d, "written_by")
    text = said(d, "office/a.vcf")

    assert text =~
             "## Jane Roe\n\nOrganisation: Acme Ltd, Sales\nTitle: Buyer\nE-mail: jane@x.test; jr@home.test\nTelephone: +1-555-0100 (voice, work)"

    assert text =~ "Address: 1 High St; rear, Town, AB1, Land (work)"
    assert text =~ "Note: Likes tea, strong."
    assert why(d, "office/a.vcf") == "in part: pictures and attached files in it are not read"
  end

  test "a mailbox: each mail a paper, a reply linked to what it answers", %{dir: dir} do
    mail = fn id, more, body ->
      "From MAILER Mon Jan  5 10:00:00 2026\nFrom: A <a@x.test>\nTo: b@x.test\nSubject: #{id}\nMessage-ID: <#{id}@x.test>\n#{more}\n#{body}\n\n"
    end

    put(dir, "a.mbox", [
      mail.("one", "", "Hello.\nFrom here on it is all one.\n>From the start."),
      mail.("two", "In-Reply-To: <one@x.test>\n", "Yes."),
      mail.("three", "References: <one@x.test> <gone@x.test>\n", "No.")
    ])

    put(dir, "b.eml", "From: b@x.test\nMessage-ID: <four@x.test>\nIn-Reply-To: <two@x.test>\n\nSo.")
    put(dir, "no.mbox", "Dear all,\n")
    put(dir, "header.mbox", "From a\nSubject: " <> String.duplicate("x", 600_000))
    d = read(dir)

    one = "office/a.mbox#one@x.test"
    assert said(d, one) =~ "Hello.\nFrom here on it is all one.\nFrom the start."
    assert thing(d, "Paper", one)["name"] == "a.mbox #1"
    assert {one, "office/a.mbox"} in ends(d, "part_of")

    assert Enum.sort(ends(d, "refers_to")) == [
             {"office/a.mbox#three@x.test", one},
             {"office/a.mbox#two@x.test", one},
             {"office/b.eml", "office/a.mbox#two@x.test"}
           ]

    assert {one, "a@x.test"} in ends(d, "written_by")
    assert why(d, "office/a.mbox") == "whole"
    assert why(d, "office/no.mbox") =~ "not a mailbox"
    assert why(d, "office/header.mbox#mail 1") =~ "headers are more than 500 KB"
  end

  @ods ~s(xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0")

  defp ods(rows),
    do:
      zip([
        {"content.xml",
         ~s(<office:document-content #{@ods}><office:body><office:spreadsheet><table:table table:name="Stock">#{rows}</table:table></office:spreadsheet></office:body></office:document-content>)}
      ])

  test ".ods: values, and what is repeated", %{dir: dir} do
    cell = fn attrs, text -> "<table:table-cell #{attrs}><text:p>#{text}</text:p></table:table-cell>" end
    s = &cell.(~s(office:value-type="string"), &1)

    put(
      dir,
      "a.ods",
      ods("""
      <table:table-row>#{s.("Part No")}#{s.("Name")}#{s.("Due")}#{s.("Paid")}</table:table-row>
      <table:table-row>#{cell.(~s(office:value-type="float" office:value="7"), "7,00")}#{s.("oak<text:s text:c=\"2\"/>board")}#{cell.(~s(office:value-type="date" office:date-value="2026-03-04"), "4/3")}#{cell.(~s(office:value-type="boolean" office:boolean-value="true"), "TRUE")}<table:table-cell table:number-columns-repeated="16000"/></table:table-row>
      <table:table-row table:number-rows-repeated="1048000"><table:table-cell table:number-columns-repeated="16384"/></table:table-row>
      """)
    )

    put(
      dir,
      "bomb.ods",
      ods(
        ~s(<table:table-row table:number-rows-repeated="2000000000"><table:table-cell table:number-columns-repeated="2000000000" office:value-type="float" office:value="1"/></table:table-row>)
      )
    )

    put(dir, "fat.ods", zip([{"content.xml", String.duplicate(" ", 60_000_000)}]))
    put(dir, "locked.ods", zip([{"META-INF/manifest.xml", "<manifest:encryption-data/>"}]))
    put(dir, "entity.ods", zip([{"content.xml", ~s(<!DOCTYPE a [<!ENTITY b "bbbb">]><a>&b;</a>)}]))
    d = read(dir)

    assert [%{"props" => %{"cells" => cells}}] = things(d, "Row")
    assert cells == %{"Part No" => 7, "Name" => "oak  board", "Due" => "2026-03-04", "Paid" => true}
    assert why(d, "office/bomb.ods") == "not read: there are more than 1000000 cells in it"
    assert why(d, "office/fat.ods") =~ "not read: there is more than 51 MB"
    assert why(d, "office/locked.ods") == "not read: it is locked with a password"
    assert why(d, "office/entity.ods") =~ "not read: the XML in it is not as OpenDocument"
  end

  @p ~s(xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships")

  defp shape(type, lines),
    do:
      ~s(<p:sp><p:nvSpPr><p:nvPr><p:ph type="#{type}"/></p:nvPr></p:nvSpPr><p:txBody>#{for l <- lines, do: "<a:p><a:r><a:t>#{l}</a:t></a:r></a:p>"}</p:txBody></p:sp>)

  defp rels(list),
    do:
      "<Relationships>" <>
        Enum.map_join(list, fn {id, kind, to} -> ~s(<Relationship Id="#{id}" Type="x/#{kind}" Target="#{to}"/>) end) <>
        "</Relationships>"

  defp pptx(slides, to \\ &"slides/slide#{&1}.xml") do
    numbered = Enum.with_index(slides, 1)

    zip(
      [
        {"ppt/presentation.xml",
         ~s(<p:presentation #{@p}><p:sldIdLst>#{for {_, i} <- numbered, do: ~s(<p:sldId id="#{255 + i}" r:id="r#{i}"/>)}</p:sldIdLst></p:presentation>)},
        {"ppt/_rels/presentation.xml.rels", rels(for {_, i} <- numbered, do: {"r#{i}", "slide", to.(i)})}
      ] ++
        Enum.flat_map(numbered, fn {{shapes, notes}, i} ->
          [
            {"ppt/slides/slide#{i}.xml", "<p:sld #{@p}><p:cSld><p:spTree>#{shapes}</p:spTree></p:cSld></p:sld>"},
            {"ppt/slides/_rels/slide#{i}.xml.rels", rels([{"n", "notesSlide", "../notesSlides/notesSlide#{i}.xml"}])},
            {"ppt/notesSlides/notesSlide#{i}.xml",
             "<p:notes #{@p}><p:cSld><p:spTree>#{shape("sldNum", ["#{i}"])}#{shape("body", notes)}</p:spTree></p:cSld></p:notes>"}
          ]
        end)
    )
  end

  test ".pptx: slides in their order, titles, tables and notes", %{dir: dir} do
    table =
      "<p:graphicFrame><a:graphic><a:graphicData><a:tbl><a:tr><a:tc><a:txBody><a:p><a:r><a:t>Grade</a:t></a:r></a:p></a:txBody></a:tc><a:tc><a:txBody><a:p><a:r><a:t>Days</a:t></a:r></a:p></a:txBody></a:tc></a:tr><a:tr><a:tc><a:txBody><a:p><a:r><a:t>A</a:t></a:r></a:p></a:txBody></a:tc></a:tr></a:tbl></a:graphicData></a:graphic></p:graphicFrame>"

    put(
      dir,
      "a.pptx",
      pptx([{shape("title", ["Leave"]) <> shape("body", ["25 days", "and Friday"]), ["Say it twice"]}, {table, []}])
    )

    put(dir, "out.pptx", pptx([{shape("title", ["x"]), []}], fn _ -> "../../etc/*" end))
    put(dir, "not.pptx", "PK nonsense")
    put(dir, "old.ppt", "x")
    d = read(dir)

    assert said(d, "office/a.pptx") ==
             "## Slide 1: Leave\n\n25 days\nand Friday\n\nNotes: Say it twice\n\n## Slide 2\n\nGrade | Days\nA"

    assert thing(d, "Paper", "office/a.pptx")["props"]["title"] == "Leave"
    assert why(d, "office/out.pptx") == "not read: there is no text in it"
    assert why(d, "office/not.pptx") == "not read: it is broken, or not a PowerPoint file"
    assert why(d, "office/old.ppt") =~ "save it as .pptx"
  end

  test "a saved web page: title, words, and the links out", %{dir: dir} do
    put(dir, "a.html", """
    <!DOCTYPE html><html><head><meta charset="utf-8"><title>Leave rules</title><style>p{}</style></head><body>
    <h1>Leave rules</h1><p>See <a class="x" href="https://example.org/a?b=1&amp;c=2">the rules</a>, <a href="#top">up</a>,
    <a href='javascript:alert(1)'>no</a> and <a href=https://example.org/b>more</a>.</p><script>var x = "<a href='https://no.test'>"</script></body></html>
    """)

    put(dir, "b.html", "<title>Template</title><h1>Real <em>heading</em></h1><p>Text")
    put(dir, "c.html", ~s(<meta charset="shift_jis"><p>) <> <<0x82, 0xA0, 1>>)
    put(dir, "d.html", "<script>draw()</script>")
    put(dir, "e.html", String.duplicate("<a ", 200_000) <> "x")
    d = read(dir)

    assert thing(d, "Paper", "office/a.html")["props"]["title"] == "Leave rules"

    assert said(d, "office/a.html") ==
             "Leave rules\n\nSee the rules, up, no and more.\n\nLinks out:\n- https://example.org/a?b=1&c=2\n- https://example.org/b"

    assert thing(d, "Paper", "office/b.html")["props"]["title"] == "Real heading"
    assert why(d, "office/c.html") == "not read: its text in shift_jis is not read"
    assert why(d, "office/d.html") =~ "there is no text in it"
    assert why(d, "office/e.html") =~ "not read"
    assert Html.text("<table><tr><td><p>Berth</p></td><td><p>2</p></td></tr></table>") == "Berth | 2"
    assert Html.text(~s(<p>a <a href="https://x.test">b</a></p><h1>c</h1>)) == "a b\n\nc"
  end

  test "notes: links between them, tags and fields", %{dir: dir} do
    put(dir, "home.md", """
    ---
    title: Home page
    tags: [house, "#garden"]
    author: nobody
    status: draft   # for now
    aliases:
      - start
    nested:
      a: 1
    text: |
      long
    ---
    # Home

    To [[Shed]], [[sub/Shed|the other]], [[nowhere]], [the plan](sub/the%20plan.md#x), [same](<sub/the plan.md>), [web](https://example.org/a.md),
    [out](../../etc/passwd) and `[[code]]`.

    ```
    [[fenced]]
    ```
    """)

    for name <- ["shed.md", "sub/shed.md", "sub/the plan.md", "code.md", "fenced.md"], do: put(dir, name, "Words.")
    put(dir, "sub/n.md", "Back to [[shed]] and [home](../home.md).")
    d = read(dir)

    assert Enum.sort(ends(d, "refers_to")) == [
             {"office/home.md", "office/shed.md"},
             {"office/home.md", "office/sub/shed.md"},
             {"office/home.md", "office/sub/the plan.md"},
             {"office/sub/n.md", "office/home.md"},
             {"office/sub/n.md", "office/sub/shed.md"}
           ]

    assert %{"title" => "Home page", "tags" => ["house", "garden"], "fields" => fields} =
             thing(d, "Paper", "office/home.md")["props"]

    assert fields == %{"title" => "Home page", "author" => "nobody", "status" => "draft", "aliases" => ["start"]}
    assert why(d, "office/home.md") =~ "some of its front matter is not read"
    assert thing(d, "Paper", "office/shed.md")["props"]["tags"] == nil
    assert Notes.front("---\n---\nx").body == "x"
    assert Notes.front("--- \nnot closed").body == "--- \nnot closed"
  end

  test "into the graph, watched: what goes from a file goes from the graph", %{ann: ann, dir: dir, n: n} do
    name = "files#{n}"

    event = fn more ->
      calendar(
        "BEGIN:VEVENT\nUID:e\nDTSTART:20260105T100000Z\nSUMMARY:Review\nORGANIZER:mailto:o#{n}@x.test\n#{more}END:VEVENT\n"
      )
    end

    card = fn org -> "BEGIN:VCARD\nVERSION:4.0\nFN:Cy Vale\nEMAIL:cy#{n}@x.test\n#{org}END:VCARD\n" end
    put(dir, "a.ics", event.("LOCATION:Hut\nRRULE:FREQ=DAILY\n"))
    put(dir, "c.vcf", card.("ORG:Acme\n"))

    put(
      dir,
      "m.mbox",
      "From x\nFrom: o#{n}@x.test\nMessage-ID: <1@x>\n\nHi.\n\nFrom x\nFrom: cy#{n}@x.test\nMessage-ID: <2@x>\nIn-Reply-To: <1@x>\n\nHo.\n"
    )

    put(dir, "n.md", "See [[c.vcf]].")

    url = "http://127.0.0.1:#{System.get_env("GRAPHBOARD_PORT", "8120")}"
    to = {url, ann["key"], "anns#{n}"}

    give = fn stated, before ->
      ExUnit.CaptureIO.capture_io(fn -> Load.give(to, "folder", stated, before) end)
    end

    graph = fn ->
      {:ok, %{"nodes" => nodes, "edges" => edges}} = Graph.picture(ann["id"], boards: ["anns#{n}"])
      by = Map.new(nodes, &{&1["id"], &1["key"]})
      links = for e <- edges, e["relation"] != "mentions", do: {by[e["source"]], e["relation"], by[e["target"]]}

      props = fn key ->
        {:ok, found} = DB.as(ann["id"], fn -> DB.one("select props from graphboard.node where key = $1", [key]) end)
        found["props"]
      end

      {Map.new(nodes, &{&1["key"], Map.put(&1, "props", props.(&1["key"]))}), MapSet.new(links)}
    end

    s = Watch.step(Watch.new(Source.Folder, [dir, name], give))
    assert s.failed == 0, "#{s.why}"
    {nodes, links} = graph.()
    event_key = "#{name}/a.ics#e"
    org = "#{name}/#organisation/acme"
    assert nodes[event_key]["props"]["location"] == "Hut"
    assert {event_key, "organised_by", "o#{n}@x.test"} in links
    assert {"cy#{n}@x.test", "part_of", org} in links
    assert {"#{name}/m.mbox#2@x", "refers_to", "#{name}/m.mbox#1@x"} in links
    assert {"#{name}/n.md", "refers_to", "#{name}/c.vcf"} in links

    # the place and the rule are gone from the event, the organisation from the card, a mail from the mailbox
    put(dir, "a.ics", event.(""))
    put(dir, "c.vcf", card.(""))
    put(dir, "m.mbox", "From x\nFrom: o#{n}@x.test\nMessage-ID: <1@x>\n\nHi.\n")
    s = Enum.reduce(1..3, s, fn _, s -> Watch.step(s) end)
    assert s.failed == 0, "#{s.why}"
    {nodes, _} = graph.()
    assert nodes[event_key]["props"]["location"] == nil
    assert nodes[event_key]["props"]["repeats"] == nil
    refute nodes[org]
    refute nodes["#{name}/m.mbox#2@x"]
    # who was in them stays, as with mails
    assert nodes["cy#{n}@x.test"]

    # loaded again by one who does not watch
    put(dir, "c.vcf", card.("ORG:Beta\n"))
    load(ann["key"], "anns#{n}", ["folder", dir, name])
    put(dir, "c.vcf", card.(""))
    load(ann["key"], "anns#{n}", ["folder", dir, name])
    {nodes, links} = graph.()
    refute nodes["#{name}/#organisation/beta"]
    refute Enum.any?(links, fn {_, r, b} -> r == "part_of" and b == "#{name}/#organisation/beta" end)

    assert DB.as(ann["id"], fn -> DB.all("select uri from graphboard.document where uri = $1", [event_key]) end) !=
             {:ok, []}

    File.rm!(Path.join(dir, "a.ics"))
    load(ann["key"], "anns#{n}", ["folder", dir, name])
    refute elem(graph.(), 0)[event_key]

    assert DB.as(ann["id"], fn -> DB.all("select uri from graphboard.document where uri = $1", [event_key]) end) ==
             {:ok, []}
  end
end
