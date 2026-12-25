defmodule Graphboard.OntologyPageTest do
  use Graphboard.Case, async: true
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  @endpoint Graphboard.Web.Endpoint

  setup %{owner: owner, n: n} do
    {:ok, admin} = Access.principal(owner, "keeper#{n}", "person")

    {:ok, _} =
      DB.as(owner, fn ->
        DB.all("update graphboard.principal set admin = true where id = $1::text::uuid", [admin["id"]])
      end)

    file = File.read!(Path.join([__DIR__, "fixtures", "fleet.ttl"])) |> String.replace("@N@", "p#{n}")
    %{admin: admin, fleet: file, ns: "http://example.org/fleetp#{n}#"}
  end

  defp open(who) do
    {:ok, page, html} = who |> browser() |> get("/ontologies") |> live()
    {page, html}
  end

  test "others may look: the catalog, what is in use, and no way to change it", %{ann: ann, n: n} do
    {page, html} = open(ann)
    assert html =~ "PROV-O" and html =~ "Linked Open Vocabularies"
    assert html =~ "anns#{n}" and not (html =~ "bobs#{n}")
    refute has_element?(page, "#own")
    refute has_element?(page, "button", "Preview")
    refute has_element?(page, "button", "Take out")

    found = page |> form("#catalog form", %{"q" => "provenance", "topic" => ""}) |> render_change()
    assert found =~ "PROV-O" and not (found =~ "FOAF")
    # what is not shown is refused all the same
    render_click(page, "catalog", %{"name" => "prov"})
    assert render_async(page, 5_000) =~ "You may not do that."
    assert open(ann) |> elem(0) |> render_click("remove", %{"name" => "systems"}) =~ "You may not do that."
  end

  test "an admin gives a file, sees what it would be, takes some of it, and takes it out", context do
    %{admin: admin, ann: ann, fleet: file, ns: ns, n: n} = context
    {page, html} = open(admin)
    # a set that came with Graphboard was not taken from a file, and is renewed with Graphboard
    assert html =~ "http://www.omg.org/spec/BPMN/20100524/MODEL"
    refute has_element?(page, "#v-bpmn", "Taken")
    refute has_element?(page, "#v-bpmn button", "Newer version")

    upload =
      file_input(page, "#own form[phx-submit=file]", :file, [%{name: "fleet.ttl", content: file, type: "text/turtle"}])

    render_upload(upload, "fleet.ttl")
    page |> form("#own form[phx-submit=file]", %{"vocabulary" => "fp#{n}"}) |> render_submit()
    html = render_async(page, 5_000)

    assert html =~ "To be the vocabulary" and html =~ "fp#{n}"
    assert html =~ "Port is there already"
    # what a file says is text
    assert html =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
    refute html =~ "<script>alert(1)"

    page |> element(~s(input[phx-value-iri="#{ns}Vanp#{n}"])) |> render_click()
    html = page |> form("#terms") |> render_submit()
    assert html =~ "fp#{n}: 2 added."

    opened = page |> element("#v-fp#{n} button", "Terms") |> render_click()
    assert opened =~ "Vehiclep#{n}"

    {anns, _} = open(ann)
    anns |> form("#boards form", %{"vocabularies" => ["fp#{n}"]}) |> render_submit()
    assert render(anns) =~ "anns#{n} keeps to fp#{n} now"

    page |> element("#v-fp#{n} button", "Take out") |> render_click()
    assert page |> element("#v-fp#{n} .asked button", "Take out") |> render_click() =~ "keeps to it"
    render_submit(anns, "keep", %{"board" => "anns#{n}"})
    page |> element("#v-fp#{n} button", "Take out") |> render_click()
    assert page |> element("#v-fp#{n} .asked button", "Take out") |> render_click() =~ "fp#{n} is taken out."
    refute has_element?(page, "#v-fp#{n}")
  end

  test "an address that is not fetched is said", %{admin: admin} do
    {page, _} = open(admin)

    page
    |> form("#own form[phx-submit=address]", %{"address" => "https://127.0.0.1/x.ttl", "vocabulary" => ""})
    |> render_submit()

    assert render_async(page, 5_000) =~ "private network"
  end
end
