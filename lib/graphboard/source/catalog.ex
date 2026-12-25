defmodule Graphboard.Source.Catalog do
  @moduledoc """
  A system as Backstage's catalog files describe it (`catalog-info.yaml`, apiVersion `backstage.io`), by the kinds of the vocabulary
  `catalog`: Component, API, Resource, System, Domain, Group, User, and their relations. A `Location` is followed to files below the
  first one's directory; nothing is fetched.

  A thing's key is its name, with its namespace before it when that is not `default`, so what has a key already on a board (a
  component put there from Morphogen's map) is the same thing. A component that provides or consumes an API of another also
  `depends_on` that component, as Morphogen's map has it. Other kinds, and what a file says beyond the relations, are left out.
  """
  @behaviour Graphboard.Source
  alias Graphboard.Source.Input

  @kinds ~w(Component API Resource System Domain Group User)
  @file_bytes 5_000_000
  @files 200
  @entities 10_000

  # field of `spec` => {kinds that have it, the kind a name without one means, relation, whether it is said the other way round}
  @fields [
    {"owner", ~w(Component API Resource System Domain), "Group", "owned_by", false},
    {"system", ~w(Component API Resource), "System", "part_of", false},
    {"domain", ~w(System), "Domain", "part_of", false},
    {"subcomponentOf", ~w(Component), "Component", "part_of", false},
    {"subdomainOf", ~w(Domain), "Domain", "part_of", false},
    {"parent", ~w(Group), "Group", "part_of", false},
    {"children", ~w(Group), "Group", "part_of", true},
    {"members", ~w(Group), "User", "member_of", true},
    {"memberOf", ~w(User), "Group", "member_of", false},
    {"providesApis", ~w(Component), "API", "provides_api", false},
    {"consumesApis", ~w(Component), "API", "consumes_api", false},
    {"dependsOn", ~w(Component Resource), "Component", "depends_on", false},
    {"dependencyOf", ~w(Component Resource), "Component", "depends_on", true}
  ]

  @impl true
  def board, do: "systems"

  @impl true
  def about, do: "A system as Backstage's catalog files describe it: its parts, their owners and their APIs."

  @impl true
  def args, do: "catalog-info.yaml"

  @impl true
  def read([file | name]) do
    path = Path.expand(file)
    {entities, left} = files([path], Path.dirname(path), MapSet.new(), [], %{elsewhere: [], kinds: [], unnamed: []})
    system = Enum.find_value(entities, &(&1.kind == "System" && &1.name))
    name = Input.name(file, List.first(name) || system || Path.basename(Path.dirname(path)))
    model(entities, name, left)
  end

  ## The files

  defp files([], _, _, entities, left), do: {Enum.reverse(entities), left}

  defp files([path | more], root, seen, entities, left) do
    cond do
      path in seen ->
        files(more, root, seen, entities, left)

      MapSet.size(seen) >= @files ->
        raise "it names more than #{@files} files"

      true ->
        documents = Input.yaml!(Input.file!(path, @file_bytes), path)

        {entities, left, more} =
          Enum.reduce(documents, {entities, left, more}, &document(&1, path, root, &2))

        if length(entities) > @entities, do: raise("there are more than #{@entities} entities in it")
        files(more, root, MapSet.put(seen, path), entities, left)
    end
  end

  defp document(nil, _, _, acc), do: acc

  defp document(%{"apiVersion" => "backstage.io/" <> _, "kind" => "Location"} = d, path, root, {entities, left, more}) do
    spec = map(d["spec"])
    targets = List.wrap(spec["target"]) ++ List.wrap(spec["targets"])

    {found, left} =
      Enum.flat_map_reduce(targets, left, fn target, left ->
        case below(target, Path.dirname(path), root) do
          [] -> {[], %{left | elsewhere: [Input.text(target, 200) | left.elsewhere]}}
          found -> {found, left}
        end
      end)

    {entities, left, more ++ found}
  end

  defp document(%{"apiVersion" => "backstage.io/" <> _, "kind" => kind} = d, _, _, {entities, left, more}) do
    meta = map(d["metadata"])
    spec = map(d["spec"])
    name = Input.text(meta["name"], 200)
    namespace = Input.text(meta["namespace"], 100)
    namespace = if namespace == "", do: "default", else: String.downcase(namespace)

    cond do
      kind not in @kinds ->
        {entities, %{left | kinds: [Input.text(kind, 60) | left.kinds]}, more}

      name == "" ->
        {entities, %{left | unnamed: [kind | left.unnamed]}, more}

      true ->
        {[%{kind: kind, name: name, namespace: namespace, meta: meta, spec: spec} | entities], left, more}
    end
  end

  defp document(_, path, _, _), do: raise("#{path} has a document that is not an entity of backstage.io")

  # the files that a target of a Location names, if they are below the first file's directory, and no link leads out of it
  defp below(target, from, root) when is_binary(target) do
    path = Path.expand(target, from)

    if String.contains?(target, "://") or not inside?(path, root),
      do: [],
      else:
        if(String.contains?(path, "*"), do: path |> Path.wildcard() |> Enum.take(@files), else: [path])
        |> Enum.filter(&(inside?(&1, root) and plain?(&1, root)))
  end

  defp below(_, _, _), do: []

  defp inside?(path, root), do: String.starts_with?(path, String.trim_trailing(root, "/") <> "/")

  defp plain?(path, root) do
    path
    |> Path.relative_to(root)
    |> Path.split()
    |> Enum.scan(root, &Path.join(&2, &1))
    |> Enum.all?(&match?({:ok, %{type: t}} when t in [:regular, :directory], File.lstat(&1)))
  end

  defp map(m) when is_map(m), do: m
  defp map(_), do: %{}

  ## The things and links

  defp model(entities, name, left) do
    known = Map.new(entities, &{ident(&1.kind, &1.namespace, &1.name), [&1.kind, key(&1.namespace, &1.name)]})

    {links, unknown} =
      Enum.flat_map_reduce(entities, [], fn e, unknown ->
        me = [e.kind, key(e.namespace, e.name)]

        Enum.flat_map_reduce(@fields, unknown, fn {field, kinds, default, relation, back}, unknown ->
          refs = if e.kind in kinds, do: List.wrap(e.spec[field]), else: []

          Enum.flat_map_reduce(refs, unknown, fn ref, unknown ->
            case ref(ref, default, e.namespace) do
              nil ->
                {[], unknown}

              {kind, namespace, to} ->
                found = known[ident(kind, namespace, to)]
                other = found || [kind, key(namespace, to)]
                unknown = if found, do: unknown, else: ["#{String.downcase(kind)}:#{key(namespace, to)}" | unknown]
                {a, b} = if back, do: {other, me}, else: {me, other}
                {[%{"source" => a, "relation" => relation, "target" => b}], unknown}
            end
          end)
        end)
      end)

    nodes =
      for e <- entities, uniq: true do
        profile = map(e.spec["profile"])

        %{
          "type" => e.kind,
          "key" => key(e.namespace, e.name),
          "name" => first([e.meta["title"], profile["displayName"], e.name]),
          "props" =>
            Input.props([
              {"about", Input.text(e.meta["description"])},
              {"type", Input.text(e.spec["type"], 200)},
              {"lifecycle", Input.text(e.spec["lifecycle"], 200)},
              {"tags", for(t <- List.wrap(e.meta["tags"]), is_binary(t), do: Input.text(t, 100))}
            ])
        }
      end

    %{
      "origin" => "catalog " <> name,
      "under" => "",
      "own" => true,
      "nodes" => Enum.uniq_by(nodes, &[&1["type"], &1["key"]]),
      "edges" => Enum.uniq(links ++ through(links)),
      "documents" => [],
      "say" =>
        Input.say([
          {"left out, a kind that is not read", left.kinds},
          {"left out, without a name", left.unnamed},
          {"not followed, a target that is not a file below the first one's directory", left.elsewhere},
          {"named but not described here (linked if the board has it)", unknown}
        ])
    }
  end

  # who consumes an API depends on who provides it
  defp through(links) do
    provide = for %{"relation" => "provides_api", "source" => a, "target" => api} <- links, do: {api, a}
    providers = Enum.group_by(provide, &elem(&1, 0), &elem(&1, 1))

    for %{"relation" => "consumes_api", "source" => ["Component", _] = a, "target" => api} <- links,
        b <- providers[api] || [],
        match?(["Component", _], b) and a != b,
        do: %{"source" => a, "relation" => "depends_on", "target" => b}
  end

  # `[<kind>:][<namespace>/]<name>`; kinds and namespaces are taken whatever the size of their letters
  defp ref(ref, default, namespace) when is_binary(ref) do
    {kind, rest} =
      case String.split(Input.text(ref, 400), ":", parts: 2) do
        [kind, rest] -> {Enum.find(@kinds, kind, &(String.downcase(&1) == String.downcase(kind))), rest}
        [rest] -> {default, rest}
      end

    {namespace, name} =
      case String.split(rest, "/", parts: 2) do
        [ns, name] -> {String.downcase(ns), name}
        [name] -> {namespace, name}
      end

    if kind in @kinds and name != "", do: {kind, namespace, name}
  end

  defp ref(_, _, _), do: nil

  defp ident(kind, namespace, name), do: {kind, namespace, String.downcase(name)}
  defp key("default", name), do: name
  defp key(namespace, name), do: namespace <> "/" <> name

  defp first(all), do: Enum.find_value(all, &if((t = Input.text(&1, 500)) != "", do: t))
end
