defmodule Graphboard.Vocabulary do
  @moduledoc """
  The ontology, in parts. A vocabulary is a set of kinds of things and links that belong together, such as `systems` (parts, flows,
  requirements) or `work` (projects, decisions). `priv/sql/014_concepts.sql` has the first ones and checks what is added: that a link
  joins what it may, and that a board which keeps to some vocabularies gets nothing of another. The name of a kind is used once,
  whatever the vocabulary.
  """
  alias Graphboard.DB

  @doc """
  Adds a vocabulary, or brings one up to date; for an admin. What it has and is not given here stays.

      %{"name" => "contracts", "iri" => "https://...", "about" => "what was agreed, and with whom",
        "terms" => [%{"name" => "Contract", "kind" => "thing", "about" => "an agreement", "iri" => "https://schema.org/...", "parent" => "Paper"},
                    %{"name" => "agreed_with", "kind" => "link", "about" => "is an agreement with", "ends" => [["Contract", "Author"]]}]}

  `"ends"` are the pairs that a link may join, `nil` for anything; without it, it joins what it likes. `"spread"` (0.5) is how much of a
  thing's activation it passes on, and `"transitive"` says that a to b and b to c is a to c. `"parent"` is a wider kind.
  """
  def add(by, given) do
    DB.as(by, fn -> put(given) end)
  catch
    {:taken, name} -> {:error, "#{name} is there already, as another kind or in another vocabulary"}
  end

  @doc false
  # as `add/2`, inside `DB.as/2`; a term that is another's is thrown as `{:taken, name}`
  def put(given) do
    terms = List.wrap(given["terms"])

    with :ok <- check(given["name"], terms) do
      DB.all(
        """
        insert into graphboard.vocabulary as v (name, iri, about) values ($1, $2, coalesce($3, ''))
        on conflict (name) do update set iri = coalesce(excluded.iri, v.iri), about = coalesce($3, v.about)
        """,
        [given["name"], given["iri"], given["about"]]
      )

      # the wider kinds may come later in the same list, so they are set when all are there
      for t <- terms do
        DB.one(
          """
          insert into graphboard.term as t (name, kind, vocabulary, spread, transitive, iri, about)
          values ($1, $2, $3, coalesce($4, 0.5), coalesce($5, false), $6, coalesce($7, ''))
          on conflict (name) do update set spread = coalesce($4, t.spread), transitive = coalesce($5, t.transitive),
                 iri = coalesce($6, t.iri), about = coalesce($7, t.about),
                 match = case when $6 is null or $6 = t.iri then t.match end
           where t.vocabulary = $3 and t.kind = $2 returning name
          """,
          [t["name"], t["kind"], given["name"], t["spread"], t["transitive"], t["iri"], t["about"]]
        ) || throw({:taken, t["name"]})
      end

      for %{"parent" => parent} = t <- terms,
          do: DB.all("update graphboard.term set parent = $2 where name = $1", [t["name"], parent])

      for %{"ends" => ends} = t <- terms do
        DB.all("delete from graphboard.term_ends where relation = $1", [t["name"]])

        for [source, target] <- ends,
            do: DB.all("insert into graphboard.term_ends values ($1, $2, $3)", [t["name"], source, target])
      end

      %{"name" => given["name"], "terms" => length(terms)}
    end
  end

  @doc """
  The board (a name) keeps to these vocabularies, beside `common` and `concepts`, which every board has; with none, it may use all.
  For whoever manages the board. What is on it already stays.
  """
  def keep(by, board, names) do
    DB.as(by, fn ->
      with %{"id" => id, "manage" => true} <-
             DB.one(
               "select id, id in (select graphboard.may(3)) as manage from graphboard.board where name = $1",
               [board]
             ) || {:error, :not_found},
           [] <- names -- Enum.map(DB.all("select name from graphboard.vocabulary"), & &1["name"]) do
        DB.all("delete from graphboard.board_vocabulary where board = $1::text::uuid", [id])

        DB.all("insert into graphboard.board_vocabulary select $1::text::uuid, unnest($2::text[])", [
          id,
          Enum.uniq(names)
        ])

        :ok
      else
        %{"manage" => false} -> {:error, :forbidden}
        [unknown | _] -> {:error, "there is no vocabulary #{unknown}"}
        error -> error
      end
    end)
  end

  @doc "The vocabularies that a board which `by` may read can use: those it keeps to, or all, where it keeps to none."
  def usable(by) do
    DB.as(by, fn ->
      """
      select v.name from graphboard.vocabulary v
       where exists (select from graphboard.board b where not exists (select from graphboard.board_vocabulary k where k.board = b.id))
          or exists (select from graphboard.board b join graphboard.board_vocabulary k on k.board = b.id where k.vocabulary = v.name)
      """
      |> DB.all()
      |> Enum.map(& &1["name"])
    end)
  end

  @doc "The vocabularies: `name`, `iri`, `about`, what an ontology was taken from, how many `terms` each has, and the `boards` that keep to it, of those the caller may read."
  def list(by) do
    DB.as(by, fn ->
      DB.all("""
      select v.name, v.iri, v.about, v.builtin, v.version, v.licence, v.source, v.hash, v.taken_at, (select count(*) from graphboard.term t where t.vocabulary = v.name) as terms,
             (select coalesce(jsonb_agg(b.name order by b.name), '[]') from graphboard.board_vocabulary k join graphboard.board b on b.id = k.board
               where k.vocabulary = v.name) as boards
        from graphboard.vocabulary v order by v.name
      """)
    end)
  end

  defp check(name, terms) do
    good? = fn t ->
      is_map(t) and is_binary(t["name"]) and t["kind"] in ["thing", "link"] and
        (t["ends"] == nil or
           (t["kind"] == "link" and is_list(t["ends"]) and
              Enum.all?(t["ends"], &match?([a, b] when (a == nil or is_binary(a)) and (b == nil or is_binary(b)), &1))))
    end

    cond do
      not (is_binary(name) and name =~ ~r/\A[a-z0-9][a-z0-9_.-]{0,59}\z/) ->
        {:error, "a vocabulary's name is of small letters, digits, and _ . -"}

      not Enum.all?(terms, good?) ->
        {:error, "each term has a name, a kind (thing or link), and, if it is a link, its ends as pairs"}

      true ->
        :ok
    end
  end
end
