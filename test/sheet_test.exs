defmodule Graphboard.SheetTest do
  use Graphboard.Case, async: true
  alias Graphboard.{Load, Source, Watch}
  alias Graphboard.Source.Folder.{Sheet, Table}

  setup %{n: n} do
    dir = Path.join(System.tmp_dir!(), "graphboard-sheets-#{n}")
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
  defp row(d, key), do: Enum.find(things(d, "Row"), &(&1["key"] == key))

  defp ends(d, relation),
    do: for(%{"relation" => ^relation} = e <- d["edges"], do: {List.last(e["source"]), List.last(e["target"])})

  @main ~s(xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships")

  # an Excel file with these sheets, each `{name, the XML of its rows}`
  defp xlsx(sheets, opts \\ []) do
    numbered = Enum.with_index(sheets, 1)
    kind = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet"
    texts = for t <- opts[:texts] || [], do: "<si>#{t}</si>"
    xfs = for id <- [0 | opts[:formats] || []], do: ~s(<xf numFmtId="#{id}"/>)

    parts =
      [
        {"xl/workbook.xml",
         ~s(<workbook #{@main}><workbookPr #{opts[:book]}/><sheets>#{for {{name, _}, i} <- numbered, do: ~s(<sheet name="#{name}" sheetId="#{i}" r:id="r#{i}"/>)}</sheets></workbook>)},
        {"xl/_rels/workbook.xml.rels",
         ~s(<Relationships>#{for {_, i} <- numbered, do: ~s(<Relationship Id="r#{i}" Type="#{kind}" Target="worksheets/s#{i}.xml"/>)}</Relationships>)},
        {"xl/sharedStrings.xml", "<sst #{@main}>#{texts}</sst>"},
        {"xl/styles.xml",
         ~s(<styleSheet #{@main}><numFmts><numFmt numFmtId="164" formatCode="dd/mm/yyyy hh:mm"/><numFmt numFmtId="165" formatCode="[Red]0.00&quot; days&quot;"/></numFmts><cellStyleXfs><xf numFmtId="14"/></cellStyleXfs><cellXfs>#{xfs}</cellXfs></styleSheet>)}
      ] ++
        for {{_, rows}, i} <- numbered,
            do: {"xl/worksheets/s#{i}.xml", "<worksheet #{@main}><sheetData>#{rows}</sheetData></worksheet>"}

    {:ok, {_, bytes}} =
      :zip.create(~c"x.xlsx", for({k, v} <- parts, do: {to_charlist(k), IO.iodata_to_binary(v)}), [:memory])

    bytes
  end

  test "values with a mark between them: quotes, new lines, and which mark it is" do
    assert Sheet.values(~s(a,b\r\n"x, y","say ""hi""\nthere"\r\n,\r\nlast,1)) ==
             {:ok,
              [{1, %{0 => "a", 1 => "b"}}, {2, %{0 => "x, y", 1 => "say \"hi\"\nthere"}}, {5, %{0 => "last", 1 => "1"}}]}

    assert {:ok, [_, {2, %{0 => "Oak", 1 => "1,50"}}, _]} = Sheet.values("Name;Price\nOak;1,50\nAsh;2,75\n")
    assert {:ok, [{2, %{0 => "a", 1 => "b"}}]} = Sheet.values("sep=|\na|b\n")
    assert {:ok, [{1, %{0 => "a,b"}}]} = Sheet.values("a,b", "\t")
    assert {:ok, [{1, %{1 => "x"}}]} = Sheet.values(",x,\n")
    assert Sheet.values("") == {:ok, []}
    assert Sheet.values(~s(a\n"b)) == {:error, "a quote that opens in line 2 is never closed"}
  end

  test "Excel: texts, numbers, days, and the result of a formula", %{dir: dir} do
    rows = """
    <row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c><c r="C1" t="inlineStr"><is><t>Paid</t></is></c><c r="D1" t="inlineStr"><is><t>Sent on</t></is></c><c r="AB1" t="inlineStr"><is><t>Note</t></is></c></row>
    <row r="3"><c r="A3"><v>1042</v></c><c r="B3"><f>1/3</f><v>0.1</v></c><c r="C3" t="b"><v>1</v></c><c r="D3" s="1"><v>46014</v></c><c r="AB3" t="str"><f>x</f><v>late</v></c></row>
    <row r="4"><c r="A4"><v>1043</v></c><c r="B4" s="3"><v>12.5</v></c><c r="C4" t="b"><v>0</v></c><c r="D4" s="2"><v>46014.75</v></c><c r="AB4" t="e"><v>#REF!</v></c></row>
    """

    texts = ["<t>Invoice No</t>", ~s(<r><t>Amount</t></r><r><t xml:space="preserve"> due</t></r><rPh><t>x</t></rPh>)]
    put(dir, "a.xlsx", xlsx([{"Invoices", rows}, {"Empty", ""}], texts: texts, formats: [14, 164, 165]))
    d = read(dir)
    assert [%{"name" => "Invoices", "props" => props}] = things(d, "Table")

    assert props == %{
             "columns" => ["Invoice No", "Amount due", "Paid", "Sent on", "Note"],
             "rows" => 2,
             "known_by" => "Invoice No"
           }

    assert %{"name" => "Invoices 1042", "props" => %{"cells" => cells}} = row(d, "office/a.xlsx#Invoices!1042")

    assert cells == %{
             "Invoice No" => 1042,
             "Amount due" => 0.1,
             "Paid" => true,
             "Sent on" => "2025-12-23",
             "Note" => "late"
           }

    assert %{"Sent on" => "2025-12-23 18:00:00", "Amount due" => 12.5, "Paid" => false, "Note" => "#REF!"} =
             row(d, "office/a.xlsx#Invoices!1043")["props"]["cells"]

    assert {"office/a.xlsx#Invoices", "office/a.xlsx"} in ends(d, "part_of")
    assert {"office/a.xlsx#Invoices!1042", "office/a.xlsx#Invoices"} in ends(d, "part_of")

    old = ~s(<row><c s="1"><v>0</v></c></row>)
    put(dir, "mac.xlsx", xlsx([{"Sheet1", old}], formats: [14], book: ~s(date1904="1")))

    put(
      dir,
      "early.xlsx",
      xlsx([{"Sheet1", ~s(<row><c s="1"><v>1</v></c><c s="1"><v>61</v></c></row>)}], formats: [14])
    )

    d = read(dir)
    assert %{"A" => "1904-01-01"} = row(d, "office/mac.xlsx#mac!row 1")["props"]["cells"]
    assert %{"A" => "1900-01-01", "B" => "1900-03-01"} = row(d, "office/early.xlsx#early!row 1")["props"]["cells"]
  end

  test "Excel: what is not as it should be is not read, and says so", %{dir: dir} do
    entity = ~s(<!DOCTYPE x [<!ENTITY e SYSTEM "file:///etc/hostname">]><workbook #{@main}>&e;</workbook>)
    {:ok, {_, entities}} = :zip.create(~c"x", [{~c"xl/workbook.xml", entity}], [:memory])
    {:ok, {_, other}} = :zip.create(~c"x", [{~c"word/document.xml", "<x/>"}], [:memory])
    put(dir, "entity.xlsx", entities)
    put(dir, "other.xlsx", other)
    put(dir, "bomb.xlsx", xlsx([{"A", "<row><c><v>1</v></c></row>" <> String.duplicate(" ", 60_000_000)}]))
    why = for %{"type" => "Paper"} = p <- read(dir)["nodes"], into: %{}, do: {p["name"], p["props"]["read"]}
    assert why["entity.xlsx"] =~ "not read: the XML in it is not as Excel writes it"
    assert why["other.xlsx"] == "not read: it is broken, or not an Excel file"
    assert why["bomb.xlsx"] == "not read: there is more than 51 MB in it once unpacked"
  end

  test "a table: what stands above it, its columns, and by what a row is known" do
    new = fn name, text ->
      {:ok, rows} = Sheet.values(text)
      Table.new("k", name, rows, 100)
    end

    t = new.("Quotes", "Acme Ltd\nExport of May,,\nCustomer,Quote No,Sum\nBell,Q-1,10\nCole,Q-2,20\nBell,Q-3,5\n,,35\n")
    assert t.above == ["Acme Ltd", "Export of May"]
    assert t.columns == ["Customer", "Quote No", "Sum"] and t.by == "Quote No"
    assert Enum.map(t.rows, & &1.key) == ["k!Q-1", "k!Q-2", "k!Q-3", "k!row 7"]
    assert Enum.map(t.rows, & &1.name) == ["Q-1", "Q-2", "Q-3", "Quotes row 7"]
    assert hd(t.rows).title == "Bell"

    # no names, so no word says what a column is
    assert %{columns: ["A", "B"], by: nil, rows: [%{key: "k!row 1"} | _]} = new.("x", "1,2\n3,4\n")
    # the first column, where its words are each there once
    assert %{by: "Customer"} = new.("Customers", "Customer,Town\nBell,York\nCole,Leeds\n")
    assert %{by: nil} = new.("Visits", "Customer,Town\nBell,York\nBell,Leeds\nBell,Hull\nCole,York\n")
    # one number typed twice
    assert %{rows: [_, %{key: "k!7 (2)"}, _]} = new.("Jobs", "ID,Town\n7,York\n7,Leeds\n8,Hull\n")
    # of two that would do, the table's own
    assert %{by: "OrderID"} = new.("orders", "QuoteID,OrderID\n1,11\n2,12\n")
    assert %{left: 1, rows: [_]} = Table.new("k", "x", [{1, %{0 => "Name"}}, {2, %{0 => "a"}}, {3, %{0 => "b"}}], 1)
    assert %{columns: ["Name", "B", "Town"]} = new.("x", "Name,,Town\na,1,York\n")
  end

  test "a number of another table's row leads to it", %{dir: dir} do
    put(dir, "quotes.csv", "ID,Customer\nQ-1,Bell\nQ-2,Cole\n")
    put(dir, "money/invoices.csv", "Invoice No,Quote No,Sum\nINV-1,Q-2,20\nINV-2,Q-9,5\nINV-3,,5\n")
    put(dir, "money/payments.csv", "Payment ID,Invoice number\nP-1,INV-1\n")
    d = read(dir)

    assert Enum.sort(ends(d, "refers_to")) == [
             {"office/money/invoices.csv#invoices!INV-1", "office/quotes.csv#quotes!Q-2"},
             {"office/money/payments.csv#payments!P-1", "office/money/invoices.csv#invoices!INV-1"}
           ]

    assert %{"status" => "provisional", "props" => %{"by" => "Quote No"}} =
             Enum.find(d["edges"], &(&1["relation"] == "refers_to" and List.last(&1["target"]) =~ "Q-2"))

    # the same number in two tables says nothing of which is meant
    put(dir, "old/quotes.csv", "ID,Customer\nQ-2,Dean\n")
    assert [{"office/money/payments.csv" <> _, _}] = ends(read(dir), "refers_to")
  end

  test "what is told of one row or customer has nothing of the rows beside it", c do
    %{dir: dir, ann: ann, board: b, n: n} = c

    put(
      dir,
      "invoices.csv",
      "Invoice No,Customer,Amount\nINV-7#{n},Bell,1840\nINV-70#{n},Cole,77123\nINV-8#{n},Dean,88123\n"
    )

    put(dir, "payments.csv", "Payment ID,Invoice No,Sum\nP-1#{n},INV-7#{n},900\nP-2#{n},INV-8#{n},99123\n")
    put(dir, "17.csv", "ID,Town\n1,York\n2,Leeds\n")
    put(dir, "note.txt", "INV-7#{n} was promised for Friday.\nCole was not asked.\n")
    load(ann["key"], "anns#{n}", ["folder", dir, "office"])
    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [thing("Cole", %{"props" => %{"labels" => ["Cole"]}})]})

    told = fn key ->
      id = id(ann, b, key)
      {:ok, %{"text" => text}} = Graph.view(ann["id"], "about", %{"ids" => [id]})
      {:ok, said} = Graph.said(ann["id"], id)
      {text, Enum.map_join(said, "\n", & &1["text"])}
    end

    {text, said} = told.("office/invoices.csv#invoices!INV-7#{n}")
    assert text =~ "- Amount: 1840; Customer: Bell; Invoice No: INV-7#{n} (office/invoices.csv#invoices!INV-7#{n})"
    # its payment, on one line, and what somebody wrote, whole
    for t <- [text, said], do: assert(t =~ "Sum: 900" and t =~ "Friday" and t =~ "Cole was not asked")
    assert said =~ "Amount: 1840"
    for t <- [text, said], other <- ["77123", "88123", "99123", "Dean", "INV-70"], do: refute(t =~ other)

    # a customer too, whatever it is, and a row whose number says nothing by itself
    {text, said} = told.("Cole")
    for t <- [text, said], do: assert(t =~ "77123" and not (t =~ "1840"))
    {text, _} = told.("office/17.csv#17!1")
    assert text =~ "- ID: 1; Town: York (" and not (text =~ "Leeds")

    # the table is all of it
    {text, said} = told.("office/invoices.csv#invoices")
    for t <- [text, said], do: assert(t =~ "1840" and t =~ "88123")
  end

  test "in the graph: a row is found, an emptied cell is gone, and only the passages that changed are new", c do
    %{dir: dir, ann: ann, n: n} = c
    name = "anns#{n}"
    run = fn -> load(ann["key"], name, ["folder", dir, "office"]) end
    lines = for i <- 1..60, do: "J#{n}-#{i},Customer #{i},#{if i == 45, do: "zebra crossing", else: "fence"}\n"
    put(dir, "jobs.csv", ["Job No,Customer,Work\n" | lines])
    assert run.() =~ "63 things"
    assert run.() =~ "0 things, 0 links, 0 documents new or changed"

    passages = fn ->
      sql =
        "select p.id, p.n, p.text from graphboard.passage p join graphboard.document d on d.id = p.document where d.uri = 'office/jobs.csv#jobs' and d.board = (select id from graphboard.board where name = $1) order by p.n"

      {:ok, rows} = DB.as(ann["id"], fn -> DB.all(sql, [name]) end)
      rows
    end

    before = passages.()
    assert Enum.map(before, & &1["n"]) == Enum.to_list(0..(length(before) - 1))

    {:ok, %{"named" => named, "passages" => [%{"place" => "Rows 42 to 61"} | _]}} =
      Graph.recall(ann["id"], "what is J#{n}-45?", boards: [name])

    assert [%{"type" => "Row", "title" => "Customer 45 · zebra crossing"}] = named

    # a whole names no part of its own
    {:ok, links} =
      DB.as(ann["id"], fn ->
        DB.all(
          "select e.relation, count(*) as n from graphboard.edge e join graphboard.board b on b.id = e.board where b.name = $1 group by 1",
          [name]
        )
      end)

    assert links == [%{"relation" => "part_of", "n" => 62}]

    put(dir, "jobs.csv", ["Job No,Customer,Work\n" | List.replace_at(lines, 44, "J#{n}-45,Customer 45,\n")])
    assert run.() =~ "1 things, 0 links, 1 documents new or changed"
    now = passages.()

    assert length(MapSet.intersection(MapSet.new(before, & &1["id"]), MapSet.new(now, & &1["id"])) |> MapSet.to_list()) >=
             length(before) - 2

    assert Enum.map(now, & &1["n"]) == Enum.to_list(0..(length(now) - 1))
    refute Enum.any?(now, &(&1["text"] =~ "zebra"))

    {:ok, %{"cells" => cells}} =
      DB.as(ann["id"], fn ->
        DB.one("select props->'cells' as cells from graphboard.node where key = $1", ["office/jobs.csv#jobs!J#{n}-45"])
      end)

    assert cells == %{"Job No" => "J#{n}-45", "Customer" => "Customer 45"}
  end

  # what is said on the way, until all of it is there: a change of this very second may be seen a second later
  defp until_said(s, said \\ "", tries \\ 40) do
    s = Watch.step(s)
    said = said <> Enum.join(all_said())

    done? =
      said =~ "gone" and
        Regex.scan(~r/(\d+) things/, said) |> Enum.map(fn [_, n] -> String.to_integer(n) end) |> Enum.sum() >= 4

    if done? or tries == 0, do: {s, said}, else: Process.sleep(100) && until_said(s, said, tries - 1)
  end

  defp all_said do
    receive do
      {:said, said} -> [said | all_said()]
    after
      0 -> []
    end
  end

  defmodule Told do
    @behaviour Graphboard.Source
    def board, do: "x"
    def read(args), do: args |> read(nil) |> elem(0)
    def look([agent]), do: agent |> Agent.get(& &1.look) |> fine()
    def read([agent], kept), do: {agent |> Agent.get(& &1.read) |> fine(), kept}
    defp fine({:raise, why}), do: raise(why)
    defp fine(x), do: x
  end

  test "watching: it waits until nothing more changes, gives what it gave before, and after a failure asks anew" do
    {:ok, there} = Agent.start_link(fn -> %{look: 1, read: %{"nodes" => [:a]}, give: :ok} end)
    test = self()
    now = fn change -> Agent.update(there, &Map.merge(&1, change)) end

    give = fn stated, before ->
      send(test, {:given, stated["nodes"], before && before["nodes"]})
      if Agent.get(there, & &1.give) != :ok, do: raise("nobody is there")
    end

    said =
      ExUnit.CaptureIO.capture_io(fn ->
        s = Watch.step(Watch.new(Told, [there], give))
        assert_received {:given, [:a], nil}
        s = Watch.step(s)
        refute_received {:given, _, _}

        # it is still being written
        now.(%{look: 2, read: %{"nodes" => [:b]}})
        s = Watch.step(s)
        now.(%{look: 3})
        s = Watch.step(s)
        refute_received {:given, _, _}
        s = Watch.step(s)
        assert_received {:given, [:b], [:a]}

        # what never rests is read all the same
        s = Enum.reduce(4..19, s, fn i, s -> now.(%{look: i}) && Watch.step(s) end)
        assert_received {:given, [:b], [:b]}

        now.(%{look: {:raise, "the disk is away"}})
        s = s |> Watch.step() |> Watch.step()
        assert s.failed == 2
        refute_received {:given, _, _}

        now.(%{look: 20, give: :fails, read: %{"nodes" => [:c]}})
        s = s |> Watch.step() |> Watch.step()
        assert_received {:given, [:c], [:b]}
        s = Watch.step(s)
        # some of it may be there
        assert_received {:given, [:c], nil}
        now.(%{give: :ok})
        s = Watch.step(s)
        assert_received {:given, [:c], nil}
        assert s.failed == 0
        Watch.step(s)
        refute_received {:given, _, _}
      end)

    assert length(String.split(said, "the disk is away")) == 2
    assert length(String.split(said, "nobody is there")) == 2
  end

  test "a folder that is watched: below it too, only what changed is read and sent, and what went is forgotten", c do
    %{dir: dir, ann: ann, board: board, n: n} = c
    url = "http://127.0.0.1:#{System.get_env("GRAPHBOARD_PORT", "8120")}"
    to = {url, ann["key"], "anns#{n}"}
    test = self()

    give = fn stated, before ->
      said = ExUnit.CaptureIO.capture_io(fn -> Load.give(to, "folder", stated, before) end)
      send(test, {:said, said})
    end

    quote = "office/deep/er/quotes.csv#quotes!Q#{n}-1"
    put(dir, "deep/er/quotes.csv", "Quote No,Customer\nQ#{n}-1,Bell\nQ#{n}-2,Cole\n")
    put(dir, "invoices.csv", "Invoice No,Quote No\nI#{n}-1,Q#{n}-1\n")
    put(dir, "a.txt", "Tea at four")
    s = Watch.step(Watch.new(Source.Folder, [dir, "office"], give))
    assert_received {:said, "folder: 11 things" <> _}

    links = fn ->
      {:ok, %{"edges" => es}} = Graph.picture(ann["id"], boards: ["anns#{n}"])
      Enum.count(es, &(&1["relation"] == "refers_to"))
    end

    assert links.() == 1
    # the invoice says which quote is meant, so the table of invoices need not
    {:ok, %{"edges" => edges}} = Graph.picture(ann["id"], boards: ["anns#{n}"])
    refute Enum.any?(edges, &(&1["relation"] == "mentions"))
    s = Watch.step(s)
    refute_received {:said, _}

    # another quote is meant, one row is new, a file is gone, and one of the same length and date is another
    put(dir, "invoices.csv", "Invoice No,Quote No\nI#{n}-1,Q#{n}-9\nI#{n}-2,\n")
    File.rm!(Path.join(dir, "a.txt"))
    {:ok, %{mtime: at}} = File.stat(Path.join(dir, "deep/er/quotes.csv"))
    put(dir, "deep/er/quotes.csv", "Quote No,Customer\nQ#{n}-1,Dean\nQ#{n}-2,Cole\n")
    File.touch!(Path.join(dir, "deep/er/quotes.csv"), at)
    {s, said} = until_said(s)

    # the invoice, the new one, the table, and the quote, at once or one after the other; the words of both tables and of the file with a row more
    assert Regex.scan(~r/(\d+) (things|links|documents)/, said)
           |> Enum.group_by(&List.last/1, &String.to_integer(Enum.at(&1, 1)))
           |> Map.new(fn {k, v} -> {k, Enum.sum(v)} end) ==
             %{"things" => 4, "links" => 1, "documents" => 3}

    assert said =~ "gone, and forgotten: office/a.txt"
    assert links.() == 0
    assert id(ann, board, "office/a.txt") == nil

    {:ok, %{"who" => who}} =
      DB.as(ann["id"], fn ->
        DB.one("select props->'cells'->>'Customer' as who from graphboard.node where key = $1", [quote])
      end)

    assert who == "Dean"

    # a file of this very second is looked at again, and there is nothing new in it
    Process.sleep(2_100)
    s = s |> Watch.step() |> Watch.step() |> Watch.step()
    for said <- all_said(), do: assert(said == "")

    # the folder is away: nothing is forgotten
    File.rename!(dir, dir <> "-away")
    ExUnit.CaptureIO.capture_io(fn -> assert Watch.step(s).failed == 1 end)
    File.rename!(dir <> "-away", dir)
    refute_received {:said, _}
    assert id(ann, board, quote)
  end

  test "a row of one file is not told the row of another customer that has the same number", c do
    %{dir: dir, ann: ann, board: b, n: n} = c
    put(dir, "invoices-2024.csv", "Invoice No,Customer,Amount\nINV-5#{n},Bell,1840\nINV-6#{n},Bell,2\n")
    put(dir, "invoices-2025.csv", "Invoice No,Customer,Amount\nINV-5#{n},Cole,77123\nINV-9#{n},Cole,3\n")
    load(ann["key"], "anns#{n}", ["folder", dir, "office"])
    assert Source.Folder.read([dir, "office"])["documents"] != []
    id = id(ann, b, "office/invoices-2024.csv#invoices-2024!INV-5#{n}")
    {:ok, %{"text" => text}} = Graph.view(ann["id"], "about", %{"ids" => [id]})
    {:ok, said} = Graph.said(ann["id"], id)
    refute text <> inspect(said) =~ "77123"
  end

  test "a table that is forgotten and read again still keeps the rows apart", c do
    %{dir: dir, ann: ann, board: b, n: n} = c
    put(dir, "invoices.csv", "Invoice No,Customer,Amount\nINV-3#{n},Bell,1840\nINV-4#{n},Cole,77123\n")
    load(ann["key"], "anns#{n}", ["folder", dir, "office"])

    # through the public `forget`, and then the folder is read again, unchanged
    {:ok, _} = Graph.forget(ann["id"], "anns#{n}", %{"nodes" => [["Table", "office/invoices.csv#invoices"]]})
    load(ann["key"], "anns#{n}", ["folder", dir, "office"])
    id = id(ann, b, "office/invoices.csv#invoices!INV-3#{n}")
    {:ok, said} = Graph.said(ann["id"], id)
    refute inspect(said) =~ "77123"
  end
end
