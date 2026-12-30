defmodule Graphboard.Modules do
  @moduledoc """
  What this Graphboard is made of, as one list: each module has a `name`, a `kind`, what it is `about`, what it `reads` and `gives`,
  whether it is `on` (`nil`: there is nothing to turn on, it is used when somebody asks), and, where there are any, its `settings`
  (names of the environment, never values) and the page `where` it is managed.

  Nothing is declared here twice: sources, steps, ontologies and actions are asked for what they are, as the one who looks may see them.
  `docs/modules.md` says how to add one of each kind, and which parts could be replaced by another program.
  """
  alias Graphboard.{Action, DB, Embedder, Grader, Load, Step, Vocabulary}

  # in the order in which something goes through them
  @kinds [
    {"source", "Sources", "read something outside into the graph"},
    {"ontology", "Ontologies", "say which kinds of things and links there are"},
    {"encoder", "Encoders", "small models that turn texts into numbers, or grade them"},
    {"step", "Steps", "are told what changed, and may add to the graph"},
    {"action", "Actions", "what people and agents may do about a thing, where a board has it on"},
    {"exporter", "Exporters", "write what is in the graph in a form that others read"},
    {"view", "Views", "answer a question to the graph as text, for a model's context"},
    {"extension", "Postgres extensions", "come with the database, and cannot be added while it runs"}
  ]

  @extensions %{
    "graph" => "Graph queries (pgGraph). Only /api/gql needs it.",
    "vector" => "Vectors, and which are near each other (pgvector).",
    "pg_trgm" => "Finds names that are written a little differently.",
    "pgcrypto" => "Keeps passwords as bcrypt."
  }

  @doc "The kinds of modules, in order: `{kind, title, what they do}`."
  def kinds, do: @kinds

  @doc "All modules, as `by` may see them; the steps are for an admin."
  def list(by) do
    with {:ok, ontologies} <- Vocabulary.list(by),
         {:ok, actions} <- Action.list(by),
         {:ok, steps} <- Step.list(by),
         {:ok, extensions} <- extensions(by) do
      {:ok,
       sources() ++ ontologies(ontologies) ++ encoders() ++ steps(steps) ++ actions(actions) ++ fixed() ++ extensions}
    end
  end

  defp sources do
    for s <- Load.sources(),
        do: module("source", s.name, s.about, reads: s.args, gives: "things, links, documents", where: "/sources")
  end

  defp ontologies(list) do
    for v <- list,
        do:
          module("ontology", v["name"], v["about"],
            gives: "#{v["terms"]} kinds",
            where: "/ontologies",
            version: v["version"]
          )
  end

  defp encoders do
    [
      module("encoder", "embedder", "Texts as vectors, so that recall also goes by likeness.",
        reads: "text",
        gives: "vectors",
        on: set?(Embedder.url()),
        settings: ~w(GRAPHBOARD_EMBEDDER_URL GRAPHBOARD_EMBEDDER_MODEL GRAPHBOARD_EMBEDDER_WAIT)
      ),
      module("encoder", "grader", "Reads the first passages of a recall once more, when the recall asks for it.",
        reads: "a question and passages",
        gives: "grades",
        on: set?(Grader.url()),
        settings: ~w(GRAPHBOARD_GRADER_URL GRAPHBOARD_GRADER_MODEL GRAPHBOARD_GRADER_WAIT)
      )
    ]
  end

  defp steps(list) do
    for s <- list do
      about =
        cond do
          s["policy"] -> "A policy: tells `#{s["policy"]["give"]["type"]}`."
          s["runs"] in ~w(embed extract wikipedia) -> "Built in: #{s["runs"]}."
          true -> "Another program, over HTTP."
        end

      module("step", s["name"], about,
        reads: wants(s["wants"]),
        gives: if(s["policy"], do: "messages", else: "things, links"),
        on: s["active"],
        where: "/sources"
      )
    end
  end

  defp actions(list) do
    for a <- list,
        do:
          module("action", a["name"], a["about"],
            reads: "a #{a["of"]["type"] || "thing"}",
            gives: "a change, or a proposal"
          )
  end

  defp fixed do
    [
      module("exporter", "ontology as Turtle", "GET /api/vocabularies/NAME/turtle",
        reads: "an ontology",
        gives: "Turtle"
      ),
      module("exporter", "board as Turtle", "GET /api/boards/NAME/turtle", reads: "a board", gives: "Turtle"),
      module(
        "view",
        "about",
        "What things are, what they are linked to and what was said of them, each with where that is from.",
        reads: "things or a text",
        gives: "text"
      )
    ]
  end

  defp extensions(by) do
    DB.as(by, fn ->
      for e <-
            DB.all(
              "select extname::text as name, extversion as version from pg_extension where extname = any($1::text[]) order by 1",
              [Map.keys(@extensions)]
            ),
          do: module("extension", e["name"], @extensions[e["name"]], version: e["version"])
    end)
  end

  defp module(kind, name, about, more),
    do:
      Enum.into(more, %{on: nil})
      |> Map.merge(%{kind: kind, name: name, about: about})
      |> Map.new(fn {k, v} -> {to_string(k), v} end)

  defp set?(url), do: url not in [nil, ""]

  defp wants(%{} = wants) do
    said = for key <- ~w(op type what), list = wants[key], do: list |> List.wrap() |> Enum.join(", ")
    if said == [], do: "every change", else: Enum.join(said, " ")
  end

  defp wants(_), do: "every change"
end
