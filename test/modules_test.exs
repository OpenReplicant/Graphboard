defmodule Graphboard.ModulesTest do
  use Graphboard.Case, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  alias Graphboard.{Load, Modules, Step, Vocabulary}
  @endpoint Graphboard.Web.Endpoint

  defp of(modules, kind), do: for(m <- modules, m["kind"] == kind, do: m["name"])

  test "has every source, ontology and extension there is, each of a known kind and saying what it is", %{ann: ann} do
    {:ok, all} = Modules.list(ann["id"])
    assert of(all, "source") == Enum.map(Load.sources(), & &1.name)
    {:ok, vocabularies} = Vocabulary.list(ann["id"])
    assert of(all, "ontology") == Enum.map(vocabularies, & &1["name"])
    assert of(all, "extension") == ~w(graph pg_trgm pgcrypto vector)
    kinds = for {kind, _, _} <- Modules.kinds(), do: kind
    for m <- all, do: assert(m["kind"] in kinds and is_binary(m["name"]))
    for m <- all, m["kind"] != "ontology", do: assert(is_binary(m["about"]), "#{m["name"]} says nothing of itself")
  end

  test "an encoder is on when it has an address, which is not told", %{ann: ann} do
    before = Application.get_env(:graphboard, :grader_url)
    on_exit(fn -> Application.put_env(:graphboard, :grader_url, before) end)
    grader = fn -> ann["id"] |> Modules.list() |> elem(1) |> Enum.find(&(&1["name"] == "grader")) end

    Application.put_env(:graphboard, :grader_url, nil)
    assert grader.()["on"] == false
    Application.put_env(:graphboard, :grader_url, "http://secret.test")
    assert grader.()["on"] == true
    refute inspect(grader.()) =~ "secret.test"
  end

  test "steps are for an admin, on the page and over the API, and their address is told to nobody", ctx do
    %{ann: ann, owner: owner, n: n} = ctx
    {:ok, _} = Step.add(owner, %{"name" => "mod#{n}", "runs" => "http://127.0.0.1:1/hidden", "active" => false})
    on_exit(fn -> Step.remove(owner, "mod#{n}") end)

    {:ok, mine} = Modules.list(ann["id"])
    assert of(mine, "step") == []
    {:ok, all} = Modules.list(owner)
    assert %{"on" => false} = step = Enum.find(all, &(&1["name"] == "mod#{n}"))
    refute inspect(step) =~ "hidden"

    {:ok, page, _} = ann |> browser() |> get("/modules") |> live()
    refute render(page) =~ "mod#{n}"
    assert page |> element("#kind-step") |> render() =~ "Only an admin sees these."
    assert page |> element("#kind-source") |> render() =~ "wordnet"

    url = "http://127.0.0.1:#{System.get_env("GRAPHBOARD_PORT", "8120")}/api/modules"
    ask = fn headers -> :httpc.request(:get, {to_charlist(url), headers}, [], body_format: :binary) end
    {:ok, {{_, 200, _}, _, body}} = ask.([{~c"authorization", ~c"Bearer #{ann["key"]}"}])
    assert of(JSON.decode!(body), "source") == of(mine, "source")
    assert {:ok, {{_, 401, _}, _, _}} = ask.([])
  end
end
