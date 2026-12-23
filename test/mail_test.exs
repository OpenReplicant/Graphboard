defmodule Graphboard.MailTest do
  use Graphboard.Case, async: true
  alias Graphboard.Source
  alias Graphboard.Source.Folder.{Html, Mail}

  setup %{n: n} do
    dir = Path.join(System.tmp_dir!(), "graphboard-mails-#{n}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  defp put(dir, name, bytes), do: File.write!(Path.join(dir, name), bytes)
  defp read(dir), do: Source.Folder.read([dir, "office"])
  defp paper(d, key), do: Enum.find(d["nodes"], &(&1["type"] == "Paper" and &1["key"] == key))
  defp document(d, key), do: Enum.find(d["documents"], &(&1["uri"] == key))
  defp said(d, key), do: document(d, key)["text"]
  defp why(d, key), do: paper(d, key)["props"]["read"]
  defp authors(d), do: for(%{"type" => "Author"} = a <- d["nodes"], into: %{}, do: {a["key"], a["name"]})

  # `{who, as}` of one mail
  defp people(d, key) do
    for %{"source" => ["Paper", ^key], "target" => ["Author", who]} = e <- d["edges"],
        do: {who, if(e["relation"] == "written_by", do: "from", else: e["props"]["as"])}
  end

  defp mail(headers, body \\ "Hello."), do: Enum.join(headers, "\r\n") <> "\r\n\r\n" <> body
  defp part(headers, body), do: Enum.join(headers, "\r\n") <> "\r\n\r\n" <> body <> "\r\n"
  defp parts(boundary, parts), do: Enum.map_join(parts, &"--#{boundary}\r\n#{&1}") <> "--#{boundary}--\r\n"
  defp mixed(type, parts), do: mail(["From: a@x.test", "Content-Type: #{type}; boundary=b"], parts("b", parts))

  # RFC 5322, appendix A.1.2 and A.1.3
  test "the addresses of RFC 5322: quoted names, names with marks, bare addresses, groups", %{dir: dir} do
    put(dir, "a.eml", """
    From: "Joe Q. Public" <john.q.public@example.com>
    To: Mary Smith <mary@x.test>, jdoe@example.org, Who? <one@y.test>
    Cc: <boss@nil.test>, "Giant; \\"Big\\" Box" <sysservices@example.net>
    Date: Tue, 1 Jul 2003 10:52:37 +0200
    Message-ID: <5678.21-Nov-1997@example.com>

    Hi everyone.
    """)

    put(dir, "b.eml", """
    From: Pete <pete@silly.example>
    To: A Group:Ed Jones <c@a.test>,joe@where.test,John <jdoe@one.test>;
    Cc: Undisclosed recipients:;
    Date: Thu, 13 Feb 1969 23:32:54 -0330
    Message-ID: <testabcd.1234@silly.example>

    Testing.
    """)

    d = read(dir)

    assert people(d, "office/a.eml") == [
             {"john.q.public@example.com", "from"},
             {"mary@x.test", "to"},
             {"jdoe@example.org", "to"},
             {"one@y.test", "to"},
             {"boss@nil.test", "cc"},
             {"sysservices@example.net", "cc"}
           ]

    assert Enum.map(people(d, "office/b.eml"), &elem(&1, 0)) ==
             ~w(pete@silly.example c@a.test joe@where.test jdoe@one.test)

    # a name is taken for the thing when it looks like one; else it is called by its address
    assert %{
             "mary@x.test" => "Mary Smith",
             "c@a.test" => "Ed Jones",
             "one@y.test" => "one@y.test",
             "pete@silly.example" => "pete@silly.example",
             "jdoe@one.test" => "jdoe@one.test"
           } = authors(d)

    assert said(d, "office/a.eml") ==
             "From: Joe Q. Public <john.q.public@example.com>\n" <>
               "To: Mary Smith <mary@x.test>, jdoe@example.org, Who? <one@y.test>\n" <>
               "Cc: boss@nil.test, Giant; \"Big\" Box <sysservices@example.net>\n" <>
               "Date: 2003-07-01\n\nHi everyone."

    assert %{"said_at" => "2003-07-01T10:52:37+02:00"} = document(d, "office/a.eml")
    assert %{"said_at" => "1969-02-13T23:32:54-03:30"} = document(d, "office/b.eml")
    assert why(d, "office/a.eml") == "whole"
    assert paper(d, "office/a.eml")["props"] == %{"date" => "2003-07-01", "read" => "whole"}
  end

  # RFC 2047, section 8
  test "words that are not ASCII, as RFC 2047 has them", %{dir: dir} do
    put(dir, "a.eml", """
    From: =?US-ASCII?Q?Keith_Moore?= <moore@cs.utk.edu>
    To: =?ISO-8859-1?Q?Keld_J=F8rn_Simonsen?= <keld@dkuug.dk>
    CC: =?ISO-8859-1?Q?Andr=E9?= Pirard <PIRARD@vm1.ulg.ac.be>
    Subject: =?ISO-8859-1?B?SWYgeW91IGNhbiByZWFkIHRoaXMgeW8=?=
     =?ISO-8859-2?B?dSB1bmRlcnN0YW5kIHRoZSBleGFtcGxlLg==?=

    x
    """)

    put(dir, "b.eml", """
    From: =?utf-8?q?caf=C3?= =?utf-8?q?=A9?= <a@x.test>
    Subject: =?iso-8859-15?q?=A4?= =?windows-1252?q?5_=96?= (=?x?q??=

    x
    """)

    d = read(dir)

    assert authors(d) == %{
             "moore@cs.utk.edu" => "Keith Moore",
             "keld@dkuug.dk" => "Keld Jørn Simonsen",
             "pirard@vm1.ulg.ac.be" => "André Pirard",
             # one word only
             "a@x.test" => "a@x.test"
           }

    # ISO-8859-2 is not read, and the word stays as it was written
    assert paper(d, "office/a.eml")["props"]["title"] ==
             "If you can read this yo=?ISO-8859-2?B?dSB1bmRlcnN0YW5kIHRoZSBleGFtcGxlLg==?="

    assert why(d, "office/a.eml") == "in part: text in its subject in iso-8859-2 is not read"
    assert paper(d, "office/b.eml")["props"]["title"] == "€5 – (=?x?q??="
    assert said(d, "office/b.eml") =~ "From: café <a@x.test>"
  end

  # made by Python 3.12.3's `email` package (`policy.SMTP`), not by hand
  test "a mail that Python wrote: two forms of the text, attachments, names folded and encoded", %{dir: dir} do
    File.cp!("test/fixtures/python.eml", Path.join(dir, "figures.eml"))
    d = read(dir)
    key = "office/figures.eml"
    title = "Quarterly figures for the café – please read before Friday’s meeting with the auditors"
    long = "Résumé of the café’s accounts for the year 2026, final version.pdf"

    assert said(d, key) ==
             "From: Zoë Ångström <zoe@example.org>\n" <>
               "To: Bob Stone <bob@example.net>, Last, First <first.last@example.com>\n" <>
               "Cc: carol@example.org\nDate: 2026-12-23\nSubject: #{title}\nAttached: figures.csv, #{long}\n\n" <>
               "Hello Bob,\n\nThe café took £1,204 this quarter, which is more than we thought it would be when we last spoke about it.\n\nZoë"

    assert why(d, key) == "in part: its attachments are not read: figures.csv, #{long}"
    assert %{"title" => ^title, "date" => "2026-12-23"} = paper(d, key)["props"]
    assert document(d, key)["title"] == "figures: #{title}"

    assert authors(d) == %{
             "zoe@example.org" => "Zoë Ångström",
             "bob@example.net" => "Bob Stone",
             "first.last@example.com" => "Last, First",
             "carol@example.org" => "carol@example.org"
           }

    assert Enum.any?(d["say"], &(&1 == "#{key}: #{why(d, key)}"))
  end

  test "mails that git wrote, with the patch in the text and attached", %{dir: dir} do
    repo = dir <> "-repo"
    File.mkdir_p!(repo)
    on_exit(fn -> File.rm_rf!(repo) end)
    who = ["-c", "user.name=Zoë Ångström", "-c", "user.email=zoe@example.org", "-c", "commit.gpgsign=false"]
    git = &({_, 0} = System.cmd("git", who ++ &1, cd: repo, env: [{"GIT_CONFIG_GLOBAL", "/dev/null"}]))
    git.(["init", "-q"])
    put(repo, "rent.txt", "Rent is due on Friday\n")
    git.(["add", "."])
    git.(["commit", "-qm", "Say when the rent is due — and to whom\n\nThe porter asked."])
    to = ["--to=Bob Stone <bob@example.net>", "--cc=carol@example.org", "--stdout", "-1", "--root"]
    {plain, 0} = System.cmd("git", ["format-patch" | to], cd: repo)
    {attached, 0} = System.cmd("git", ["format-patch", "--attach" | to], cd: repo)
    put(dir, "plain.eml", plain)
    put(dir, "attached.eml", attached)
    d = read(dir)

    for key <- ["office/plain.eml", "office/attached.eml"] do
      assert people(d, key) == [{"zoe@example.org", "from"}, {"bob@example.net", "to"}, {"carol@example.org", "cc"}]
      assert paper(d, key)["props"]["title"] == "[PATCH] Say when the rent is due — and to whom"
      assert said(d, key) =~ "The porter asked."
    end

    assert said(d, "office/plain.eml") =~ "+Rent is due on Friday"
    assert why(d, "office/plain.eml") == "whole"
    assert why(d, "office/attached.eml") =~ ~r/\Ain part: its attachments are not read: .*\.patch\z/
  end

  test "of the parts: the text, and what else there is by name", %{dir: dir} do
    html = part(["Content-Type: text/html; charset=windows-1252"], "<p>Caf\xE9 &amp; bar</p>")
    logo = part(["Content-Type: image/png", "Content-ID: <logo>", "Content-Disposition: inline"], "png")
    pdf = part(["Content-Type: application/pdf; name=\"=?utf-8?q?pr=C3=A9cis.pdf?=\""], "x")
    forwarded = part(["Content-Type: message/rfc822"], mail(["From: z@z.test"], "Inner secret"))

    put(dir, "html.eml", mixed("multipart/related", [html, logo]))
    put(dir, "mixed.eml", mixed("multipart/mixed", [part([], "First."), pdf, forwarded, part([], "Signature.")]))

    stub = part(["Content-Type: text/plain"], "")
    put(dir, "stub.eml", mixed("multipart/alternative", [stub, html]))

    put(
      dir,
      "b64.eml",
      mail(
        ["From: a@x.test", "Content-Transfer-Encoding: base64", "Content-Type: text/plain; charset=utf-16"],
        Base.encode64(<<0xFF, 0xFE>> <> :unicode.characters_to_binary("naïve", :utf8, {:utf16, :little}))
      )
    )

    put(dir, "mbox.eml", "From a@x.test Wed Dec 23 09:15:00 2026\nFrom: a@x.test\n\nKept.\n")

    put(
      dir,
      "signed.eml",
      mixed("multipart/signed", [part([], "Signed words."), part(["Content-Type: application/pgp-signature"], "sig")])
    )

    d = read(dir)
    assert said(d, "office/html.eml") == "From: a@x.test\n\nCafé & bar"
    assert why(d, "office/html.eml") == "whole"
    assert said(d, "office/mixed.eml") == "From: a@x.test\nAttached: précis.pdf, a mail\n\nFirst.\n\nSignature."
    refute said(d, "office/mixed.eml") =~ "secret"
    assert said(d, "office/stub.eml") == "From: a@x.test\n\nCafé & bar"
    assert said(d, "office/b64.eml") == "From: a@x.test\n\nnaïve"
    assert said(d, "office/mbox.eml") == "From: a@x.test\n\nKept."
    assert said(d, "office/signed.eml") == "From: a@x.test\n\nSigned words."
    assert why(d, "office/signed.eml") == "whole"
  end

  test "HTML: the words, where lines begin, and nothing of scripts and styles" do
    html = """
    <!DOCTYPE html><html><head><title>T</title><style>a > b {}</style></head><body>
    <!-- not > this --><div title="a > b">One
    two</div><ul><li>first</li><li>second</li></ul>
    <table><tr><td>Grade</td><td>Days</td></tr><tr><td>A</td><td>25</td></tr></table>
    <p>3 < 4 &lt; 5 &eacute;&#233;&#xE9; &nbsp;&unknown; &#99999999;</p><script>if (a < b) "</p>"</SCRIPT><br/>end
    """

    assert Html.text(html) ==
             "One two\n\n- first\n- second\n\nGrade | Days\n\nA | 25\n\n3 < 4 < 5 ééé &unknown; &#99999999;\n\nend"

    assert Html.text("<p>cut <a href='x") == "cut"
    assert Html.text("<style>never closed") == ""
    assert Html.text("<!-- never closed") == ""
  end

  test "what cannot be read is there, with the reason, and one does not stop the others", %{dir: dir} do
    put(dir, "empty.eml", "")
    put(dir, "text.eml", "Rent is due on Friday.\n")
    put(dir, "noone.eml", "Subject: hello\n\nx\n")
    put(dir, "picture.eml", <<0x89, "PNG\r\n", 26, 10, 0, 0, 0, 13>>)
    put(dir, "outlook.eml", <<0xD0, 0xCF, 0x11, 0xE0, 0, 0, 0, 0>>)
    put(dir, "kept.msg", <<0xD0, 0xCF, 0x11, 0xE0, 0, 0, 0, 0>>)
    put(dir, "head.eml", "From: a@x.test\nX: " <> String.duplicate("a", 600_000) <> "\n\nx")
    put(dir, "long.eml", mail(["From: a@x.test"], String.duplicate("word ", 700_000)))

    put(
      dir,
      "locked.eml",
      mail(["From: a@x.test", "To: b@x.test", "Content-Type: multipart/encrypted; boundary=b"], "x")
    )

    put(
      dir,
      "smime.eml",
      mail(["From: a@x.test", "Content-Type: application/pkcs7-mime; smime-type=enveloped-data"], "x")
    )

    put(dir, "charset.eml", mail(["From: a@x.test", "Content-Type: text/plain; charset=koi8-r"], "x"))
    put(dir, "uu.eml", mail(["From: a@x.test", "Content-Transfer-Encoding: x-uuencode"], "x"))
    put(dir, "noparts.eml", mail(["From: a@x.test", "Content-Type: multipart/mixed; boundary=b"], "nothing"))

    put(
      dir,
      "cut.eml",
      mail(["From: a@x.test", "Content-Type: multipart/mixed; boundary=b"], "--b\r\n\r\nHalf of it")
    )

    deep =
      Enum.reduce(1..15, part([], "bottom"), fn n, inner ->
        part(["Content-Type: multipart/mixed; boundary=b#{n}"], parts("b#{n}", [inner]))
      end)

    put(dir, "deep.eml", "From: a@x.test\r\n" <> deep)
    put(dir, "when.eml", mail(["From: Jane", "To: Bob, Smith <s@x.test>", "Date: next Tuesday"]))
    many = Enum.map_join(1..250, ",\r\n ", &"p#{&1}@x.test")
    put(dir, "many.eml", mail(["From: a@x.test", "To: #{many}"]))
    put(dir, "good.eml", mail(["From: a@x.test"]))
    d = read(dir)

    for {name, why} <- [
          {"empty.eml", "not read: it is empty"},
          {"text.eml", "not read: it is broken, or not a mail: it does not begin with a header such as From:"},
          {"noone.eml", "not read: it is broken, or not a mail: it has no From and no Date"},
          {"picture.eml", "not read: it is broken, or not a mail: it does not begin with a header such as From:"},
          {"outlook.eml", "not read: it is an Outlook mail (.msg) under another name, or locked"},
          {"kept.msg", "not read: it is a mail as Outlook keeps it: save it as .eml"},
          {"head.eml", "not read: its headers are more than 500 KB"},
          {"long.eml", "not read: there are more than 3 MB of text in it"},
          {"locked.eml", "in part: it is encrypted, so what it says is not read"},
          {"smime.eml", "in part: it is encrypted, so what it says is not read"},
          {"charset.eml", "in part: its text in koi8-r is not read"},
          {"uu.eml", "in part: text encoded as x-uuencode is not read"},
          {"noparts.eml", "in part: it is broken: its parts are not where it says"},
          {"cut.eml", "in part: it breaks off before its end"},
          {"deep.eml", "in part: parts more than 10 deep in one another are not read"},
          {"when.eml",
           "in part: its date is not understood; its sender has no address; 1 of those it is to have no address"},
          {"many.eml", "in part: only the first 200 of 250 it is to are linked"},
          {"good.eml", "whole"}
        ],
        do: assert({name, why(d, "office/" <> name)} == {name, why})

    assert people(d, "office/locked.eml") == [{"a@x.test", "from"}, {"b@x.test", "to"}]
    assert said(d, "office/cut.eml") =~ "Half of it"
    assert said(d, "office/when.eml") == "From: Jane\nTo: Bob, Smith <s@x.test>\n\nHello."
    assert length(people(d, "office/many.eml")) == 201
    assert said(d, "office/kept.msg") =~ "was not read"
  end

  # Postgres takes no NUL, and one such mail must not stop the load of the others
  test "a NUL in a mail, written or encoded, is left out", %{dir: dir} do
    put(dir, "a.eml", "From: a\0b@x.test\nTo: =?utf-8?q?=00?= <c@x.test>\nSubject: =?utf-8?q?=00hi?=\n\nx\0y")
    d = read(dir)
    refute inspect(d, limit: :infinity, printable_limit: :infinity) =~ "\\0"
    assert paper(d, "office/a.eml")["props"]["title"] == "hi"
    assert people(d, "office/a.eml") == [{"ab@x.test", "from"}, {"c@x.test", "to"}]
  end

  test "whatever the bytes, a mail is read or refused" do
    :rand.seed(:exsss, {1, 2, 3})
    sample = File.read!("test/fixtures/python.eml")
    size = byte_size(sample)

    for _ <- 1..3_000 do
      at = :rand.uniform(size) - 1
      length = min(:rand.uniform(40), size - at)
      junk = Enum.random(["\"", "(", "=?", "\n", "\n\n", "--", ";*0*=", <<0xFF, 0>>, "<", "%", ""])
      broken = binary_part(sample, 0, at) <> junk <> binary_part(sample, at + length, size - at - length)

      case Mail.read(broken) do
        {:mail, %{text: text}} -> assert String.valid?(text)
        {:error, why} -> assert is_binary(why)
      end
    end
  end

  test "loaded: who wrote to whom is found; again changes nothing; what changed and what went", c do
    %{dir: dir, ann: ann, board: board} = c
    name = "anns#{c.n}"
    run = fn -> load(ann["key"], name, ["folder", dir, "office"]) end

    from = "From: Zed Quill <zed@quill.example>"
    date = "Date: Wed, 23 Dec 2026 09:15:00 +0100"
    to = ["To: Mary Moss <mary@moss.example>", "Cc: ada@fern.example"]
    put(dir, "a.eml", mail([from, date, "Subject: Walruses" | to], "The walruses arrive on Monday."))
    put(dir, "b.eml", mail([from, date, "To: ada@fern.example"], "Tea at four."))

    assert run.() =~ "2 documents new or changed"
    assert run.() =~ "0 things, 0 links, 0 documents new or changed"

    zed = id(ann, board, "zed@quill.example")
    mary = id(ann, board, "mary@moss.example")
    ada = id(ann, board, "ada@fern.example")
    a = id(ann, board, "office/a.eml")
    b = id(ann, board, "office/b.eml")

    linked = fn who, link ->
      {:ok, %{"nodes" => nodes}} = Graph.neighbours(ann["id"], [who], links: [link], way: "in", hops: 1)
      nodes |> Enum.map(& &1["id"]) |> List.delete(who) |> Enum.sort()
    end

    assert linked.(zed, "written_by") == Enum.sort([a, b])
    assert linked.(mary, "sent_to") == [a]
    assert linked.(ada, "sent_to") == Enum.sort([a, b])

    {:ok, %{"passages" => found}} = Graph.recall(ann["id"], "walruses", boards: [name])
    assert [%{"uri" => "office/a.eml", "title" => "a: Walruses", "text" => text} | _] = found
    assert text =~ "From: Zed Quill <zed@quill.example>\nTo: Mary Moss <mary@moss.example>"

    # by the name, and by the address
    for question <- ["what did Zed Quill send?", "what came from zed@quill.example?"] do
      {:ok, %{"named" => named}} = Graph.recall(ann["id"], question, boards: [name])
      assert {question, Enum.map(named, & &1["id"])} == {question, [zed]}
    end

    put(dir, "a.eml", mail([from, date, "To: ada@fern.example"], "The walruses arrive on Tuesday."))
    File.rm!(Path.join(dir, "b.eml"))
    assert run.() =~ "gone, and forgotten: office/b.eml"
    assert linked.(mary, "sent_to") == []
    assert linked.(ada, "sent_to") == [a]
    assert linked.(zed, "written_by") == [a]
  end

  test "a broken From with no angle brackets does not make up an address" do
    {:mail, m} = Mail.read("From: Jane jane@corp.test\n\nhi\n")
    assert [%{address: a}] = m.from
    assert a in [nil, "jane@corp.test"]
  end

  test "the senders of one mail have a limit too, as those it is to have" do
    from = Enum.map_join(1..5_000, ",", &"p#{&1}@x.test")
    {:mail, m} = Mail.read("From: #{from}\n\nhi\n")
    assert length(m.from) <= 200
  end

  test "an apostrophe in an attribute without quotes does not swallow the rest of the mail" do
    assert Html.text("<p title=Joe's>Do not pay</p><p>the old account</p>") =~ "Do not pay"
  end
end
