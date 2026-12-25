defmodule Graphboard.Ontology do
  @moduledoc """
  Published ontologies, taken as vocabularies (`Graphboard.Vocabulary`): there is no second store of kinds. `priv/ontologies.json`
  is the catalog that comes with it: standard ontologies, and repositories that hold many.

  An admin reads one (`read/2`: from the catalog, from an address, or the file itself), sees what it would be (`preview/2`) and takes
  what is wanted of it (`take/3`). A class becomes a kind of thing, an object property a kind of link. The name of a kind is used once,
  whatever the vocabulary: a term whose IRI a kind has already can be that kind, and one whose name another has is given the vocabulary's
  name in front, unless the admin says otherwise. Nothing that is there is taken over.
  """
  alias Graphboard.{Access, DB, Graph, Vocabulary}
  alias Graphboard.Ontology.{Fetch, Model}
  alias Graphboard.RDF

  @accept "text/turtle, application/rdf+xml;q=0.9, application/xml;q=0.5, */*;q=0.1"

  @doc "The catalog: `%{\"checked\", \"ontologies\", \"repositories\"}`."
  def catalog do
    :graphboard |> Application.app_dir("priv/ontologies.json") |> File.read!() |> JSON.decode!()
  end

  @doc """
  The catalog with the words and the topic that are asked for, each ontology with the vocabulary it was taken as (`"taken"`), if it
  was, and whether the catalog has a newer `version` (`"newer"`).
  """
  def catalog(by, words \\ "", topic \\ "") do
    %{"ontologies" => ontologies, "repositories" => repositories} = all = catalog()
    {:ok, vocabularies} = Vocabulary.list(by)
    words = words |> to_string() |> String.downcase() |> String.split()

    wanted? = fn e ->
      text =
        String.downcase(Enum.join([e["name"], e["title"], e["about"], e["topic"], e["publisher"], e["namespace"]], " "))

      topic in [nil, "", e["topic"]] and Enum.all?(words, &String.contains?(text, &1))
    end

    ontologies =
      for e <- ontologies, wanted?.(e) do
        had =
          Enum.find(
            vocabularies,
            &(not &1["builtin"] and (&1["iri"] == e["namespace"] or &1["source"] == e["address"]))
          )

        Map.merge(e, %{
          "taken" => had && had["name"],
          "newer" => had != nil and had["version"] != e["version"] and e["version"] != "not stated"
        })
      end

    %{
      "checked" => all["checked"],
      "ontologies" => ontologies,
      "repositories" => Enum.filter(repositories, wanted?),
      "topics" => (all["ontologies"] ++ all["repositories"]) |> Enum.map(& &1["topic"]) |> Enum.uniq() |> Enum.sort()
    }
  end

  @doc """
  Searches a repository of the catalog that has an API without a key (`lov`, `ols`); for an admin, since the server asks it. Each
  result has a `title`, `about`, `iri`, `licence` and what `read/2` takes to read it.
  """
  def search(by, repository, words, opts \\ []) do
    words = words |> to_string() |> String.trim() |> String.slice(0, 200)

    cond do
      not admin?(by) ->
        {:error, :forbidden}

      words == "" ->
        {:ok, []}

      true ->
        q = URI.encode_www_form(words)

        case repository do
          "lov" ->
            with {:ok, got} <- json("https://lov.linkeddata.es/dataset/api/v2/vocabulary/search?q=#{q}", opts),
                 do: {:ok, lov(got)}

          "ols" ->
            with {:ok, got} <- json("https://www.ebi.ac.uk/ols4/api/v2/ontologies?search=#{q}&size=20", opts),
                 do: {:ok, ols(got)}

          _ ->
            {:error, "that repository is not searched from here"}
        end
    end
  end

  defp json(url, opts) do
    with {:ok, body, _} <- Fetch.get(url, [accept: "application/json"] ++ opts) do
      case JSON.decode(body) do
        {:ok, got} -> {:ok, got}
        _ -> {:error, "its answer is not JSON"}
      end
    end
  end

  # what a repository answers is data from elsewhere: only texts of it are kept, and only so much
  defp short(x) when is_binary(x), do: String.slice(x, 0, 400)
  defp short([x | _]), do: short(x)
  defp short(_), do: ""

  defp lov(%{"results" => results}) when is_list(results) do
    for %{"_source" => %{"uri" => iri, "prefix" => prefix} = s} <- Enum.take(results, 20), is_binary(prefix) do
      %{
        "title" => short(s["http://purl.org/dc/terms/title@en"] || prefix),
        "about" => short(s["http://purl.org/dc/terms/description@en"]),
        "iri" => short(iri),
        "licence" => "see its file",
        "read" => %{"repository" => "lov", "id" => short(prefix)}
      }
    end
  end

  defp lov(_), do: []

  defp ols(%{"elements" => elements}) when is_list(elements) do
    for %{"ontologyId" => id} = e <- elements, address = https(e["ontologyPurl"]) do
      %{
        "title" => short(e["title"] || id),
        "about" => short(e["description"]),
        "iri" => short(e["iri"]),
        "licence" => short(if(is_map(e["license"]), do: e["license"]["label"], else: e["license"])),
        "read" => %{"address" => address}
      }
    end
  end

  defp ols(_), do: []

  defp https("http://" <> rest), do: "https://" <> rest
  defp https("https://" <> _ = url), do: url
  defp https(_), do: nil

  @doc """
  Reads an ontology; for an admin. `given` says which: `%{"name" => "prov"}` of the catalog, `%{"address" => "https://..."}`,
  `%{"file" => "the text of it"}`, or `%{"repository" => "lov", "id" => "foaf"}`. `"vocabulary"` names it, else its own prefix does.
  With `"format"` (`turtle`, `xml`) the file is taken as that. `opts` are those of `Fetch.get/2`.
  """
  def read(by, given, opts \\ []) do
    if admin?(by) do
      with {:ok, data, known} <- data(given, opts),
           {:ok, triples} <- RDF.read(data, base: known["address"], format: format(known["format"] || given["format"])) do
        model = Model.of(triples)

        if model["terms"] == [] do
          {:error, "no classes and no object properties are declared in it"}
        else
          iri =
            known["namespace"] || model["iri"] || namespace(model["terms"]) || known["address"] || "urn:graphboard:file"

          # its own terms first, so that they are shown first and get the plain names: schema.org also declares those of others
          terms =
            Enum.sort_by(model["terms"], &{not String.starts_with?(&1["iri"], iri), &1["kind"] == "link", &1["iri"]})

          {:ok,
           Map.merge(model, %{
             "terms" => terms,
             "iri" => iri,
             "title" => known["title"] || model["title"] || iri,
             "about" => known["about"] || model["title"] || "",
             "version" => known["version"] || model["version"] || "not stated",
             "licence" => known["licence"] || model["licence"] || "not stated",
             "address" => known["address"],
             "hash" => Base.encode16(:crypto.hash(:sha256, data), case: :lower),
             "triples" => length(triples),
             "vocabulary" => word(given["vocabulary"] || known["name"] || model["prefix"] || last(iri))
           })}
        end
      end
    else
      {:error, :forbidden}
    end
  end

  defp format("xml"), do: "xml"
  defp format("turtle"), do: "turtle"
  defp format(_), do: nil

  defp data(%{"file" => text}, _) when is_binary(text) do
    if byte_size(text) <= 20_000_000, do: {:ok, text, %{}}, else: {:error, "the file is larger than 20 MB"}
  end

  defp data(%{"name" => name}, opts) do
    case Enum.find(catalog()["ontologies"], &(&1["name"] == name)) do
      nil ->
        {:error, "the catalog has no ontology of that name"}

      entry ->
        with {:ok, body, _} <- Fetch.get(entry["address"], [accept: @accept] ++ opts), do: {:ok, body, entry}
    end
  end

  defp data(%{"address" => url}, opts) do
    with {:ok, body, at} <- Fetch.get(url, [accept: @accept] ++ opts),
         do: {:ok, body, %{"address" => at |> String.split("#") |> hd()}}
  end

  defp data(%{"repository" => "lov", "id" => id}, opts) when is_binary(id) do
    with {:ok, got} <-
           json("https://lov.linkeddata.es/dataset/api/v2/vocabulary/info?vocab=#{URI.encode_www_form(id)}", opts),
         %{"versions" => versions, "uri" => iri} when is_list(versions) <- got,
         [latest | _] <-
           versions
           |> Enum.filter(&match?(%{"fileURL" => "https://lov.linkeddata.es/" <> _}, &1))
           |> Enum.sort_by(&to_string(&1["issued"]), :desc),
         {:ok, body, _} <- Fetch.get(latest["fileURL"], [accept: @accept] ++ opts) do
      {:ok, body,
       %{
         "address" => latest["fileURL"],
         "namespace" => short(iri),
         "name" => id,
         "version" => short(latest["name"]),
         "format" => "turtle"
       }}
    else
      {:error, why} -> {:error, why}
      _ -> {:error, "LOV has no file of it"}
    end
  end

  defp data(_, _), do: {:error, "say which: `name` of the catalog, an `address`, or the `file` itself"}

  # the address that most of its terms begin with
  defp namespace(terms) do
    terms
    |> Enum.frequencies_by(&String.replace(&1["iri"], ~r/[^#\/:]*\z/, ""))
    |> Enum.max_by(&elem(&1, 1), fn -> {nil, 0} end)
    |> elem(0)
  end

  defp last(iri), do: iri |> String.split(["#", "/", ":"], trim: true) |> List.last()

  # a vocabulary's name
  defp word(text) do
    word =
      (text || "")
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9_.-]+/, "-")
      |> String.replace(~r/\A[^a-z0-9]+|[^a-z0-9]+\z/, "")
      |> String.slice(0, 40)

    if word == "", do: "ontology", else: word
  end

  @doc """
  What `onto` (of `read/2`) would be here, for an admin: it, with each term's `name`, its `status` (`taken`: of this vocabulary
  already; `existing`: it is a kind of another vocabulary, `of`, which has its IRI; `clash`: the name is another's, and
  `suggested` is in `name`; `new`), how many things are of it (`used`), and `differs`: what a newer file changes of what was taken. `same_iri` names a kind with its IRI
  that it is not taken to be, unless the admin gives it that name.
  """
  def preview(by, onto) do
    if admin?(by) do
      DB.as(by, fn ->
        there = there()

        with {:ok, vocabulary} <- vocabulary(onto) do
          terms = named(onto["terms"], there, vocabulary, %{})

          Map.merge(onto, %{
            "vocabulary" => vocabulary,
            "terms" => terms,
            "differs" => differs(terms, there, vocabulary)
          })
        end
      end)
    else
      {:error, :forbidden}
    end
  end

  # the kinds that there are, by name, with their vocabulary and how many things are of each
  defp there do
    used =
      Map.new(
        DB.all("""
        select type as name, count(*) as n from graphboard.node group by 1
        union all select relation, count(*) from graphboard.edge group by 1
        """),
        &{&1["name"], &1["n"]}
      )

    for t <-
          DB.all("""
          select t.name, t.kind, t.vocabulary, t.iri, t.match, t.parent, t.about,
                 exists (select from graphboard.vocabulary v where v.name = t.vocabulary and v.taken_at is not null) as taken,
                 (select coalesce(jsonb_agg(jsonb_build_array(e.source, e.target) order by e.source, e.target), '[]') from graphboard.term_ends e where e.relation = t.name) as ends
            from graphboard.term t
          """),
        into: %{},
        do: {t["name"], Map.put(t, "used", used[t["name"]] || 0)}
  end

  # the name under which it is taken: its vocabulary's if it was taken before; else the one asked for, unless a vocabulary of
  # another ontology has that
  defp vocabulary(onto) do
    all = DB.all("select name, iri, builtin from graphboard.vocabulary")

    cond do
      had = Enum.find(all, &(not &1["builtin"] and &1["iri"] == onto["iri"])) ->
        {:ok, had["name"]}

      Enum.any?(all, &(&1["name"] == onto["vocabulary"])) ->
        {:error, "there is a vocabulary #{onto["vocabulary"]} already, of something else: give it another name"}

      true ->
        {:ok, onto["vocabulary"]}
    end
  end

  # each term with its name and status; `asked` are the names that the admin gives, by IRI
  defp named(terms, there, vocabulary, asked) do
    by_iri =
      there |> Map.values() |> Enum.filter(& &1["iri"]) |> Enum.group_by(&{&1["iri"], &1["kind"]})

    # what a term of this vocabulary is narrower than or joins: a kind that the admin named before stays the one that was meant
    referred =
      for {_, t} <- there,
          t["vocabulary"] == vocabulary,
          name <- [t["parent"] | List.flatten(t["ends"])],
          into: MapSet.new(),
          do: name

    # first those that are kinds already, so that their names are not given to others
    {terms, used} =
      Enum.map_reduce(terms, MapSet.new(Map.keys(there)), fn t, used ->
        had = by_iri[{t["iri"], t["kind"]}] || []
        own = Enum.find(had, &(&1["vocabulary"] == vocabulary))
        wanted = asked[t["iri"]]
        local = plain(t)

        # of several with the IRI: the one asked for, else the one whose name its own begins with, such as `Part` for `PartUsage`
        other =
          Enum.min_by(had, &{&1["name"] != wanted, not String.starts_with?(local, &1["name"]), &1["name"]}, fn ->
            nil
          end)

        cond do
          own ->
            {Map.merge(t, %{"name" => own["name"], "status" => "taken", "used" => own["used"]}), used}

          other && (wanted == other["name"] or (wanted == nil and (same?(other, local) or other["name"] in referred))) ->
            {Map.merge(t, %{
               "name" => other["name"],
               "status" => "existing",
               "of" => other["vocabulary"],
               "used" => other["used"]
             }), used}

          other ->
            {Map.put(t, "same_iri", other["name"]), used}

          true ->
            {t, used}
        end
      end)

    {terms, _} =
      Enum.map_reduce(terms, used, fn
        %{"status" => _} = t, used ->
          {t, used}

        t, used ->
          local = asked[t["iri"]] || plain(t)
          status = if MapSet.member?(used, local), do: "clash", else: "new"
          name = free(local, vocabulary, used)
          {Map.merge(t, %{"name" => name, "status" => status, "wanted" => local, "used" => 0}), MapSet.put(used, name)}
      end)

    terms
  end

  # A kind with a `match` is not the term of its `iri`, only near it (`Decision`, of which `prov:Entity` is wider). One that was not taken
  # from an ontology is the term on its own only when the names agree too.
  defp same?(kind, local) do
    bare = &(&1 |> String.downcase() |> String.replace("_", ""))
    kind["match"] == nil and (kind["taken"] or bare.(kind["name"]) == bare.(local))
  end

  # the name that the standard gives it; where that is a number, as in OBO's ontologies, its label
  defp plain(%{"local" => local, "label" => label, "kind" => kind}) do
    if label && local =~ ~r/\A([A-Za-z]{1,12}_)?[A-Z]?\d+\z/ do
      words = label |> String.split(~r/[^\p{L}\p{N}]+/u, trim: true)

      case kind do
        "thing" -> Enum.map_join(words, &upfirst/1)
        "link" -> Enum.join(words, "_")
      end
    else
      String.replace(local, ~r/[^\p{L}\p{N}_.\-]+/u, "_")
    end
    |> String.slice(0, 60)
    |> case do
      "" -> "term"
      name -> name
    end
  end

  defp upfirst(word) do
    {first, rest} = String.split_at(word, 1)
    String.upcase(first) <> rest
  end

  defp free(name, vocabulary, used) do
    if MapSet.member?(used, name) do
      prefixed = "#{vocabulary}_#{name}"

      Enum.find(Stream.concat([prefixed], Stream.map(2..10_000, &"#{prefixed}_#{&1}")), &(not MapSet.member?(used, &1)))
    else
      name
    end
  end

  # what the file says of the terms that were taken, where that is not what is kept, and what it no longer has or has newly
  defp differs(terms, there, vocabulary) do
    own = for {_, t} <- there, t["vocabulary"] == vocabulary, do: t

    if own == [] do
      nil
    else
      taken = for %{"status" => "taken"} = t <- terms, into: %{}, do: {t["name"], t}
      written = for w <- writes(Map.values(taken), terms, there), into: %{}, do: {w["name"], w}

      changed =
        for %{"name" => name} = had <- own,
            new = written[name],
            what =
              [
                new["about"] != had["about"] && "about",
                new["parent"] != had["parent"] &&
                  "wider kind (#{had["parent"] || "none"} to #{new["parent"] || "none"})",
                new["ends"] && Enum.sort(new["ends"]) != Enum.sort(had["ends"]) && "what it joins"
              ]
              |> Enum.filter(& &1),
            what != [],
            do: %{"name" => name, "what" => what}

      %{
        "changed" => Enum.sort_by(changed, & &1["name"]),
        "gone" => Enum.sort(for t <- own, not Map.has_key?(taken, t["name"]), do: t["name"]),
        "new" => Enum.count(terms, &(&1["status"] in ["new", "clash"]))
      }
    end
  end

  @doc """
  Takes the terms with these IRIs of `onto` (of `read/2`), for an admin, with the wider kinds they need and the kinds their links
  join. Those taken before are brought up to date with the file; with no IRIs that is all it does. `names` gives terms names of the
  admin's choice by IRI: a new one, or that of a kind which has the same IRI, and then it is that kind.
  """
  def take(by, onto, iris, names \\ %{}) do
    if admin?(by) do
      DB.as(
        by,
        fn ->
          there = there()

          with {:ok, vocabulary} <- vocabulary(onto),
               :ok <- names(names, onto["terms"], there) do
            all = named(onto["terms"], there, vocabulary, names)
            by_iri = Map.new(all, &{&1["iri"], &1})
            unknown = Enum.reject(iris, &by_iri[&1])
            asked = for %{"iri" => iri, "status" => status} <- all, iri in iris or status == "taken", do: by_iri[iri]

            cond do
              unknown != [] ->
                {:error,
                 "there is no kind #{hd(unknown)} in it (a property whose values are texts or numbers is not one)"}

              asked == [] ->
                {:error, "no term was chosen"}

              true ->
                write(onto, vocabulary, asked, all, there)
            end
          end
        end,
        60_000
      )
    else
      {:error, :forbidden}
    end
  catch
    {:taken, name} -> {:error, "#{name} is there already, as another kind or in another vocabulary"}
  end

  defp names(names, terms, there) do
    iris = Map.new(terms, &{&1["iri"], &1["kind"]})

    Enum.find_value(names, :ok, fn
      {iri, name} when is_binary(name) ->
        had = there[name]

        cond do
          not (name =~ ~r/\A[\p{L}_][\p{L}\p{N}_.\-]{0,59}\z/u) ->
            {:error, "a term's name is of letters, digits, and _ . -"}

          had && (had["iri"] != iri or had["kind"] != iris[iri]) ->
            {:error, "#{name} is there already, and means something else"}

          true ->
            nil
        end

      _ ->
        {:error, "a name is a text"}
    end)
  end

  defp write(onto, vocabulary, asked, all, there) do
    by_iri = Map.new(all, &{&1["iri"], &1})
    chosen = close(asked, by_iri, outside(there, by_iri))
    mine = Enum.filter(chosen, &(&1["status"] != "existing"))
    terms = writes(mine, all, there)

    case Vocabulary.put(%{
           "name" => vocabulary,
           "iri" => onto["iri"],
           "about" => String.slice(onto["about"], 0, 500),
           "terms" => terms
         }) do
      {:error, why} ->
        {:error, why}

      _ ->
        DB.all(
          """
          update graphboard.vocabulary set version = $2, licence = $3, source = coalesce($4, source), hash = $5, taken_at = now()
           where name = $1
          """,
          [vocabulary, onto["version"], String.slice(onto["licence"], 0, 2_000), onto["address"], onto["hash"]]
        )

        %{
          "vocabulary" => vocabulary,
          "added" => for(t <- mine, t["status"] != "taken", do: t["name"]),
          "updated" => for(%{"status" => "taken"} = t <- mine, do: t["name"]),
          "used" => for(%{"status" => "existing"} = t <- chosen, do: %{"name" => t["name"], "of" => t["of"]}),
          "renamed" => for(%{"status" => "clash"} = t <- mine, do: %{"wanted" => t["wanted"], "name" => t["name"]})
        }
    end
  end

  # the asked terms, the wider kinds they need, and for a side of a link with no kind chosen or there, all that it names
  defp close(asked, by_iri, outside) do
    chosen = Map.new(asked, &{&1["iri"], &1})

    ends =
      for %{"kind" => "link"} = l <- asked,
          side <- [l["sources"], l["targets"]],
          Enum.all?(side, &(by_iri[&1] || outside[&1])),
          not Enum.any?(side, &(chosen[&1] || outside[&1] || by_iri[&1]["status"] in ["taken", "existing"])),
          iri <- side,
          by_iri[iri],
          do: by_iri[iri]

    wider(asked ++ ends, chosen, by_iri)
  end

  defp wider([], chosen, _), do: Map.values(chosen)

  defp wider([t | rest], chosen, by_iri) do
    chosen = Map.put(chosen, t["iri"], t)

    case t["status"] != "existing" && parent(t, by_iri, chosen) do
      %{"iri" => iri} = p when not is_map_key(chosen, iri) -> wider([p | rest], chosen, by_iri)
      _ -> wider(rest, chosen, by_iri)
    end
  end

  # a kind has one wider kind here: of several, one that is there or chosen already, else one of the same namespace
  defp parent(%{"kind" => "thing"} = t, by_iri, chosen) do
    space = String.replace(t["iri"], ~r/[^#\/:]*\z/, "")

    t["parents"]
    |> Enum.filter(&(by_iri[&1] && by_iri[&1]["kind"] == "thing" && &1 != t["iri"]))
    |> Enum.min_by(
      &{by_iri[&1]["status"] not in ["taken", "existing"], not is_map_key(chosen, &1),
       not String.starts_with?(&1, space), &1},
      fn -> nil end
    )
    |> then(&(&1 && by_iri[&1]))
  end

  defp parent(_, _, _), do: nil

  # kinds that are there, by IRI, for what a file names without declaring it: under the same rule as what it declares
  defp outside(there, declared) do
    for {name, %{"kind" => "thing", "iri" => iri} = t} <- Enum.sort(there, :desc),
        iri != nil and not is_map_key(declared, iri),
        same?(t, last(iri)),
        into: %{},
        do: {iri, name}
  end

  # the terms as `Graphboard.Vocabulary.put/1` takes them
  defp writes(terms, all, there) do
    by_iri = Map.new(all, &{&1["iri"], &1})
    chosen = Map.new(terms, &{&1["iri"], &1})
    # what is a kind now, or will be: a link can join only those
    kind = fn iri ->
      t = by_iri[iri]
      t && t["kind"] == "thing" && (chosen[iri] || t["status"] in ["taken", "existing"]) && t["name"]
    end

    outside = outside(there, by_iri)

    side = fn
      [] ->
        [nil]

      iris ->
        names = Enum.map(iris, &(kind.(&1) || outside[&1]))
        # a kind that is not known here cannot be named: then anything, so that nothing the standard allows is refused
        cond do
          not Enum.all?(iris, &(by_iri[&1] || outside[&1])) -> [nil]
          Enum.any?(names) -> Enum.filter(names, & &1)
          true -> [nil]
        end
    end

    for t <- terms do
      write = %{"name" => t["name"], "kind" => t["kind"], "iri" => t["iri"], "about" => t["about"]}

      case t["kind"] do
        "thing" ->
          p = parent(t, by_iri, chosen)
          Map.put(write, "parent", p && kind.(p["iri"]))

        "link" ->
          ends =
            for a <- side.(t["sources"]), b <- side.(t["targets"]), a != nil or b != nil, uniq: true, do: [a, b]

          Map.merge(write, %{"ends" => ends, "transitive" => t["transitive"]})
      end
    end
  end

  @doc "The kinds of a vocabulary, each with its `iri`, `parent`, `ends` and how many things or links are of it (`used`)."
  def terms(by, vocabulary) do
    DB.as(by, fn ->
      if DB.one("select 1 as x from graphboard.vocabulary where name = $1", [vocabulary]),
        do:
          there()
          |> Map.values()
          |> Enum.filter(&(&1["vocabulary"] == vocabulary))
          |> Enum.sort_by(&{&1["kind"] == "link", &1["name"]}),
        else: {:error, :not_found}
    end)
  end

  @doc """
  Takes a vocabulary and its kinds out, for an admin, when nothing uses it: no thing or link is of one of its kinds, no board keeps
  to it, and no action, expectation or kind of another vocabulary names one. What came with Graphboard stays.
  """
  def remove(by, name) do
    if admin?(by) do
      DB.as(by, fn ->
        case DB.one("select builtin from graphboard.vocabulary where name = $1", [name]) do
          nil -> {:error, :not_found}
          %{"builtin" => true} -> {:error, "#{name} came with Graphboard, and stays"}
          _ -> remove(name)
        end
      end)
    else
      {:error, :forbidden}
    end
  end

  defp remove(name) do
    own = "(select name from graphboard.term where vocabulary = $1)"

    uses =
      DB.all(
        """
        select 'things or links are of its kinds' as what
         where exists (select from graphboard.node where type in #{own}) or exists (select from graphboard.edge where relation in #{own})
        union all select 'the board ' || b.name || ' keeps to it' from graphboard.board_vocabulary k join graphboard.board b on b.id = k.board
         where k.vocabulary = $1
        union all select 'the action ' || a.name || ' is for one of its kinds' from graphboard.action a where a.type in #{own}
        union all select 'an expectation is of one of its kinds' where exists (select from graphboard.expectation where type in #{own})
        union all select 'the kind ' || t.name || ' of ' || t.vocabulary || ' is narrower than one of its kinds'
          from graphboard.term t where t.vocabulary <> $1 and t.parent in #{own}
        union all select distinct 'the link ' || e.relation || ' of another vocabulary joins one of its kinds' from graphboard.term_ends e
         where e.relation not in #{own} and (e.source in #{own} or e.target in #{own})
        """,
        [name]
      )

    if uses == [] do
      DB.all("delete from graphboard.term_ends where relation in #{own}", [name])
      DB.all("update graphboard.term set parent = null where vocabulary = $1", [name])
      DB.all("delete from graphboard.term where vocabulary = $1", [name])
      DB.all("delete from graphboard.vocabulary where name = $1", [name])
      :ok
    else
      {:error, "#{name} is used: " <> Enum.map_join(Enum.take(uses, 8), "; ", & &1["what"])}
    end
  end

  @doc false
  def admin?(by), do: Graph.uuid?(by) and match?(%{"admin" => true}, Access.me(by))
end
