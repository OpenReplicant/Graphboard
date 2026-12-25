defmodule Graphboard.Source.OpenAPI do
  @moduledoc """
  What a service offers, from its OpenAPI 3 description in JSON or YAML: the API, its operations (path, method, summary, parameters) and
  the named schemas that they take (`request_body`) and answer with (`response`, those of a success). Only as deep as answers "what can
  this service do": the fields of a schema are named, not followed. Each operation, and the API with the list of them, is also a document.

  The API's key is NAME, the word after the file or else the file's name; with the name of an API of a catalog it is the same thing. An
  operation's key is `NAME#GET /path`, a schema's `NAME#Name`. References are followed only within the file.
  """
  @behaviour Graphboard.Source
  alias Graphboard.Source.Input

  @methods ~w(get put post delete options head patch trace)
  @operations 5_000
  @listed 100

  @impl true
  def board, do: "systems"

  @impl true
  def about, do: "What a service offers, from its OpenAPI 3 description in JSON or YAML."

  @impl true
  def args, do: "openapi.yaml [NAME]"

  @impl true
  def read([file | name]) do
    default = Path.basename(file) |> Path.rootname()
    model(Input.file!(file), Input.name(file, List.first(name) || default), file)
  end

  @doc "What `Graphboard.Graph.add/3` takes, from the text of a description; its API is called `name`."
  def model(text, name, path \\ "the file") do
    spec = decode(text, path)

    unless is_map(spec) and String.starts_with?(to_string_or(spec["openapi"]), "3."),
      do: raise("#{path} is not OpenAPI 3: it has no `openapi: 3.…` (Swagger 2 is converted by other tools)")

    info = map(spec["info"])
    api = %{"type" => "API", "key" => name, "name" => first([info["title"], name]), "props" => api_props(spec, info)}
    paths = map(spec["paths"])

    {operations, outside} =
      Enum.flat_map_reduce(Enum.sort_by(paths, &to_string_or(elem(&1, 0))), [], fn {at, item}, outside ->
        {item, outside} = follow(item, spec, outside)
        at = Input.text(to_string_or(at), 500)

        Enum.flat_map_reduce(@methods, outside, fn method, outside ->
          case item[method] do
            %{} = operation ->
              operation(spec, name, at, method, item, operation, outside) |> then(fn {o, out} -> {[o], out} end)

            _ ->
              {[], outside}
          end
        end)
      end)

    if length(operations) > @operations, do: raise("there are more than #{@operations} operations in it")

    schemas = operations |> Enum.flat_map(&(&1.takes ++ &1.gives)) |> Enum.uniq() |> Enum.sort()
    declared = map(map(spec["components"])["schemas"])

    schema_things =
      for schema <- schemas, of = map(declared[schema]) do
        %{
          "type" => "Schema",
          "key" => name <> "#" <> schema,
          "name" => schema,
          "props" =>
            Input.props([
              {"about", Input.text(of["description"])},
              {"fields", of |> fields(spec) |> Enum.take(@listed)}
            ])
        }
      end

    links =
      Enum.flat_map(operations, fn o ->
        me = ["Operation", o.thing["key"]]
        to = &%{"source" => me, "relation" => &1, "target" => ["Schema", name <> "#" <> &2]}

        [%{"source" => me, "relation" => "part_of", "target" => ["API", name]}] ++
          for(s <- o.takes, do: to.("request_body", s)) ++ for(s <- o.gives, do: to.("response", s))
      end)

    can =
      for o <- operations,
          do:
            "- #{o.thing["props"]["method"]} #{o.thing["props"]["path"]}: #{o.thing["props"]["about"] || o.thing["name"]}"

    overview =
      Enum.join(
        Enum.reject([api["props"]["about"], if(can != [], do: "It can:\n" <> Enum.join(can, "\n"))], &is_nil/1),
        "\n\n"
      )

    documents =
      for {thing, text} <- [{api, overview} | Enum.map(operations, &{&1.thing, &1.words})], text != "" do
        %{
          "uri" => thing["key"],
          "title" => if(thing["type"] == "API", do: thing["name"], else: "#{api["name"]}: #{thing["name"]}"),
          "text" => text,
          "about" => [thing["type"], thing["key"]]
        }
      end

    %{
      "origin" => "openapi",
      "under" => name <> "#",
      "nodes" => [api | Enum.map(operations, & &1.thing)] ++ schema_things,
      "edges" => Enum.uniq(links),
      "documents" => documents,
      "say" =>
        Input.say([
          {"not followed, a reference to outside the file", outside},
          {"left out", List.duplicate("webhook", map_size(map(spec["webhooks"])))}
        ])
    }
  end

  defp decode(text, path) do
    if String.starts_with?(String.trim_leading(text), "{") do
      case JSON.decode(text) do
        {:ok, spec} -> spec
        _ -> raise "#{path} is not JSON"
      end
    else
      text |> Input.yaml!(path) |> List.first()
    end
  end

  defp api_props(spec, info) do
    servers = for %{"url" => url} <- List.wrap(spec["servers"]), do: Input.text(url, 500)

    Input.props([
      {"about", Input.text(info["description"])},
      {"version", Input.text(info["version"], 100)},
      {"url", List.first(servers)}
    ])
  end

  defp operation(spec, name, at, method, item, operation, outside) do
    verb = String.upcase(method)

    # those of the path hold for each operation, unless it says its own of the same name and place
    {parameters, outside} =
      Enum.map_reduce(
        List.wrap(item["parameters"]) ++ List.wrap(operation["parameters"]),
        outside,
        &follow(&1, spec, &2)
      )

    parameters =
      parameters
      |> Enum.filter(&Map.has_key?(&1, "name"))
      |> Map.new(&{{to_string_or(&1["name"]), to_string_or(&1["in"])}, &1["required"] == true})
      |> Enum.sort()
      |> Enum.take(@listed)
      |> Enum.map(fn {{name, place}, required} ->
        Input.text("#{name} (#{place}#{if required, do: ", required"})", 200)
      end)

    {body, outside} = follow(operation["requestBody"], spec, outside)
    {takes, take_words} = content(body, spec)
    responses = Enum.sort_by(map(operation["responses"]), &to_string_or(elem(&1, 0)))
    success = Enum.filter(responses, &String.starts_with?(to_string_or(elem(&1, 0)), "2"))
    success = if success == [], do: Enum.filter(responses, &(to_string_or(elem(&1, 0)) == "default")), else: success

    {answers, outside} =
      Enum.map_reduce(success, outside, fn {status, response}, outside ->
        {response, outside} = follow(response, spec, outside)
        {schemas, words} = content(response, spec)
        {{schemas, Input.text("#{status}: #{words || line(response["description"])}", 300)}, outside}
      end)

    gives = answers |> Enum.flat_map(&elem(&1, 0)) |> Enum.uniq()
    given = Enum.map(answers, &elem(&1, 1))
    summary = line(operation["summary"])
    description = Input.text(operation["description"], 4_000)

    thing = %{
      "type" => "Operation",
      "key" => "#{name}##{verb} #{at}",
      "name" => first([operation["operationId"], "#{verb} #{at}"]),
      "props" =>
        Input.props([
          {"method", verb},
          {"path", at},
          {"about", if(summary == "", do: Input.text(description, 500), else: summary)},
          {"parameters", parameters},
          {"takes", take_words},
          {"gives", given},
          {"tags", for(t <- List.wrap(operation["tags"]), is_binary(t), do: Input.text(t, 100))},
          {"deprecated", operation["deprecated"] == true || nil}
        ])
    }

    words =
      [
        "#{verb} #{at}" <> if(summary != "", do: ": #{summary}", else: ""),
        description,
        parameters != [] && "Takes: " <> Enum.join(parameters, ", "),
        take_words && "Takes as its body: #{take_words}",
        given != [] && "Gives: " <> Enum.join(given, "; "),
        operation["deprecated"] == true && "It is deprecated."
      ]
      |> Enum.filter(&(&1 not in [nil, false, ""]))
      |> Enum.join("\n")

    {%{thing: thing, takes: takes, gives: gives, words: words}, outside}
  end

  # `{named schemas, in words}` of a request body or a response: of its JSON if it has that, else of the first
  defp content(body, _spec) do
    content = map(map(body)["content"])

    case Enum.sort_by(content, fn {type, _} ->
           {not String.contains?(to_string_or(type), "json"), to_string_or(type)}
         end) do
      [{_, media} | _] ->
        {schemas, words} = shape(map(media)["schema"], 0)
        {schemas, words && Input.text(words, 300)}

      [] ->
        {[], nil}
    end
  end

  defp shape(%{"$ref" => "#/components/schemas/" <> ref}, _), do: {[unescape(ref)], unescape(ref)}

  defp shape(%{"type" => "array"} = s, depth) when depth < 5 do
    {schemas, words} = shape(s["items"], depth + 1)
    {schemas, "array of " <> (words || "values")}
  end

  defp shape(%{} = s, depth) when depth < 5 do
    case Enum.find(~w(allOf oneOf anyOf), &is_list(s[&1])) do
      nil ->
        case {map(s["properties"]), s["type"]} do
          {properties, _} when map_size(properties) > 0 ->
            {[],
             "an object with " <>
               (properties
                |> Map.keys()
                |> Enum.map(&to_string_or/1)
                |> Enum.sort()
                |> Enum.take(20)
                |> Enum.join(", "))}

          {_, type} when is_binary(type) ->
            {[], type}

          _ ->
            {[], nil}
        end

      of ->
        parts = Enum.map(Enum.take(s[of], 20), &shape(&1, depth + 1))
        words = parts |> Enum.map(&elem(&1, 1)) |> Enum.reject(&is_nil/1)
        joint = if of == "allOf", do: " and ", else: " or "
        {parts |> Enum.flat_map(&elem(&1, 0)) |> Enum.uniq(), if(words != [], do: Enum.join(words, joint))}
    end
  end

  defp shape(_, _), do: {[], nil}

  # the names of a schema's fields, also of what it is made of (`allOf`)
  defp fields(schema, spec, depth \\ 0) do
    own = schema |> Map.get("properties") |> map() |> Map.keys() |> Enum.map(&Input.text(to_string_or(&1), 100))

    more =
      if depth < 5,
        do:
          Enum.flat_map(List.wrap(schema["allOf"]), fn part ->
            fields(elem(follow(part, spec, []), 0), spec, depth + 1)
          end),
        else: []

    Enum.uniq(Enum.sort(own) ++ more)
  end

  # what a `$ref` within the file points at; `{it, the references to elsewhere so far}`
  defp follow(value, spec, outside, n \\ 0)

  defp follow(%{"$ref" => "#/" <> pointer}, spec, outside, n) when n < 10 do
    found =
      pointer
      |> String.split("/")
      |> Enum.reduce(spec, fn part, at -> map(at)[unescape(part)] end)

    follow(found, spec, outside, n + 1)
  end

  defp follow(%{"$ref" => ref}, _, outside, _), do: {%{}, [Input.text(to_string_or(ref), 100) | outside]}
  defp follow(value, _, outside, _), do: {map(value), outside}

  defp unescape(part), do: part |> String.replace("~1", "/") |> String.replace("~0", "~")

  defp map(m) when is_map(m), do: m
  defp map(_), do: %{}

  # a key or a value of YAML may be a number
  defp to_string_or(x) when is_binary(x) or is_number(x) or is_atom(x), do: to_string(x)
  defp to_string_or(_), do: ""

  defp line(text), do: text |> Input.text(500) |> String.split() |> Enum.join(" ")
  defp first(all), do: Enum.find_value(all, &if((t = line(&1)) != "", do: t))
end
