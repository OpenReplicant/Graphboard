defmodule Graphboard.Embedding do
  @moduledoc """
  Vectors of passages and of things (`priv/sql/037_embeddings.sql`). Each says which model made it, and only those of one model are compared. A model that
  puts words, sounds and pictures in one space makes a clip near the words for it: `like/3` then gives the things that it may be. That is a likeness and no
  fact: there is always a nearest one.
  """
  alias Graphboard.DB

  @kinds ~w(text sound picture video)

  @doc """
  Keeps vectors of things: `model`, `kind` (`text` if none is said) and `vectors`, each with its `thing` (`[type, key]`), its `vector` and, where a thing has several
  of a kind, which `part` it is (the address of a clip). The same one again takes the place of what was there.
  """
  def put(principal, board, %{"model" => model, "vectors" => [_ | _] = vectors} = asked) do
    kind = asked["kind"] || "text"
    sizes = vectors |> Enum.map(&size(&1["vector"])) |> Enum.uniq()

    cond do
      kind not in @kinds -> {:error, "`kind` is one of #{Enum.join(@kinds, ", ")}"}
      not is_binary(model) -> {:error, "`model` is the name of the model that made them"}
      nil in sizes or length(sizes) > 1 -> {:error, "each vector is a list of numbers, all as many"}
      true -> DB.as(principal, fn -> keep(board, model, kind, hd(sizes), vectors) end, 60_000)
    end
  end

  def put(_, _, _), do: {:error, "`model` and `vectors` are needed"}

  defp keep(board, model, kind, size, vectors) do
    with :ok <- known(model, size) do
      rows =
        for %{"thing" => [type, key]} = v <- vectors,
            do: %{type: type, key: key, part: v["part"] || "", vector: text(v["vector"])}

      %{"n" => n} =
        DB.one(
          """
          with x as (select distinct on (type, key, part) * from jsonb_to_recordset($4) as x(type text, key text, part text, vector text)),
          done as (insert into graphboard.embedding as e (board, node, kind, part, model, vector)
            select n.board, n.id, $3, x.part, $2, x.vector::public.halfvec from x join graphboard.node n on n.board = $1::text::uuid and n.type = x.type and n.key = x.key
            on conflict (node, model, kind, part) where node is not null do update set vector = excluded.vector, at = now() returning 1)
          select count(*) as n from done
          """,
          [board, model, kind, rows]
        )

      if n == length(Enum.uniq_by(rows, &{&1.type, &1.key, &1.part})) and length(rows) == length(vectors),
        do: %{"kept" => n},
        else: {:error, "not there: #{length(vectors) - n} of the things"}
    end
  end

  @doc "Inside `DB.as/2`: `:ok` when `model` makes vectors of `size` numbers. One that is new is added."
  def known(model, size) do
    if of(model) == nil, do: DB.all("select graphboard.embedding_model($1, $2)", [model, size])

    case of(model) do
      ^size -> :ok
      other -> {:error, "the vectors of #{model} have #{other} numbers, not #{size}"}
    end
  end

  @doc "Inside `DB.as/2`: how many numbers the vectors of `model` have, or `nil` when there are none of it."
  def of(model) do
    with %{"size" => size} <- DB.one("select size from graphboard.embedding_model where name = $1", [model]), do: size
  end

  @doc "Inside `DB.as/2`: keeps the vector of a passage, unless that was replaced meanwhile."
  def passage(id, model, vector) do
    with :ok <- known(model, length(vector)) do
      DB.all(
        """
        insert into graphboard.embedding (board, passage, model, vector) select board, id, $2, $3::text::public.halfvec from graphboard.passage where id = $1::text::uuid
        on conflict (passage, model, kind, part) where passage is not null do update set vector = excluded.vector, at = now()
        """,
        [id, model, text(vector)]
      )
    end
  end

  @doc """
  The things whose vectors of `model` are nearest to `vector`, the nearest first, each with how `alike` they are (1 is the same) and by which `kind` and `part`. `opts`: `:kind`,
  `:kinds` (of things), `:boards`, `:limit` (10).
  """
  def like(principal, %{"model" => model, "vector" => vector}, opts) do
    DB.as(principal, fn ->
      with size when size != nil and size == length(vector) <- of(model) do
        limit = min(opts[:limit] || 10, 200)
        # several vectors may be of one thing
        near =
          near(:node, text(vector), model, limit * 4, boards: opts[:boards], kind: opts[:kind], kinds: opts[:kinds])

        things =
          DB.all(
            "select n.id, n.type, n.key, n.name, b.name as board from graphboard.node n join graphboard.board b on b.id = n.board where n.id = any($1::text[]::uuid[]) and n.status <> 'retired'",
            [Enum.map(near, & &1["id"])]
          )
          |> Map.new(&{&1["id"], &1})

        things =
          for %{"id" => id} = n <- Enum.uniq_by(near, & &1["id"]),
              t = things[id],
              do: Map.merge(t, %{"alike" => 1 - n["far"], "kind" => n["kind"], "part" => n["part"]})

        %{"things" => Enum.take(things, limit)}
      else
        nil -> {:error, "there are no vectors of #{model}"}
        size -> {:error, "the vectors of #{model} have #{size} numbers, not #{length(vector)}"}
      end
    end)
  end

  def like(_, _, _), do: {:error, "`model` and `vector` are needed"}

  @doc """
  Inside `DB.as/2`: what is nearest to `vector` (as Postgres reads it) among the vectors of `model`, of passages or of things (`:node`): `id`, `far`, `kind`, `part`.

  The index holds everyone's: what may not be read is passed over after the search, and a few that are far from the others may not be reached by it at all. So whoever may
  read fewer than `:few` has each compared, and only above that is the index used, with room to look further than by default.
  """
  def near(what, vector, model, limit, opts \\ []) when what in [:passage, :node] do
    case of(model) do
      nil ->
        []

      size ->
        # the name and the size stand in the text, as they do in the index: a name has no signs that could end it (its check)
        far = "(e.vector::public.halfvec(#{size})) operator(public.<=>) $2::text::public.halfvec(#{size})"

        mine = """
        e.model = '#{model}' and e.#{what} is not null and ($1::text[] is null or e.board in (select id from graphboard.board where name = any($1)))
         and ($3::text is null or e.kind = $3) and ($4::text[] is null or exists (select from graphboard.node n where n.id = e.node and n.type = any($4)))
        """

        given = [opts[:boards], vector, opts[:kind], opts[:kinds]]
        few = opts[:few] || 20_000

        count =
          "select count(*) as n from (select from graphboard.embedding e where $2::text is not null and #{mine} limit $5) x"

        if DB.one(count, given ++ [few])["n"] < few do
          DB.all(
            "with mine as materialized (select e.#{what} as id, e.kind, e.part, #{far} as far from graphboard.embedding e where #{mine}) select * from mine order by far, id limit $5",
            given ++ [limit]
          )
        else
          DB.all(
            "select set_config('hnsw.max_scan_tuples', '100000', true), set_config('hnsw.scan_mem_multiplier', '16', true), set_config('hnsw.iterative_scan', 'strict_order', true)"
          )

          DB.all(
            "select e.#{what} as id, e.kind, e.part, #{far} as far from graphboard.embedding e where #{mine} order by #{far} limit $5",
            given ++ [limit]
          )
        end
    end
  end

  defp size(v) when is_list(v) and v != [], do: if(Enum.all?(v, &is_number/1), do: length(v))
  defp size(_), do: nil
  defp text(v), do: JSON.encode!(v)
end
