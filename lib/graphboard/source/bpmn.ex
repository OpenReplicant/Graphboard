defmodule Graphboard.Source.BPMN do
  @moduledoc """
  A process in BPMN 2.0 XML, by the kinds of the vocabulary `bpmn`: processes, participants and lanes; tasks, sub-processes, call
  activities, events and gateways; sequence and message flows, data objects and stores, and what is attached to what. A sequence flow
  has its `condition`. Each process is also written out as sentences, so that a question finds what follows what.

  A thing's key is `NAME#id`, where NAME is the file's (or the word after the file). What is not of these (annotations, groups, the
  drawing) is left out, and the load says how much. A file with a DTD is refused: BPMN needs none.
  """
  @behaviour Graphboard.Source
  alias Graphboard.Source.Input

  @bpmn "http://www.omg.org/spec/BPMN/20100524/MODEL"
  @bytes 5_000_000
  @elements 50_000
  @deep 100

  @tasks ~w(task userTask serviceTask scriptTask manualTask sendTask receiveTask businessRuleTask)
  @events ~w(startEvent endEvent intermediateCatchEvent intermediateThrowEvent boundaryEvent)
  @gateways ~w(exclusiveGateway parallelGateway inclusiveGateway eventBasedGateway complexGateway)
  @containers ~w(process subProcess transaction adHocSubProcess)
  @nodes @tasks ++ @events ++ @gateways ++ ~w(subProcess transaction adHocSubProcess callActivity)
  # said of, or read from, what holds it
  @read @nodes ++
          ~w(definitions process collaboration participant laneSet lane childLaneSet flowNodeRef sequenceFlow messageFlow
             conditionExpression documentation incoming outgoing dataObject dataObjectReference dataStore dataStoreReference
             dataInputAssociation dataOutputAssociation sourceRef targetRef extensionElements)

  @impl true
  def board, do: "systems"

  @impl true
  def about, do: "A process in BPMN 2.0: its tasks, events and gateways, and what follows what."

  @impl true
  def args, do: "process.bpmn [NAME]"

  @impl true
  def read([file | name]) do
    default = Path.basename(file) |> Path.rootname()
    model(Input.bytes!(file, @bytes), Input.name(file, List.first(name) || default))
  end

  @doc "What `Graphboard.Graph.add/3` takes, from the bytes of a BPMN file called `name`."
  def model(bytes, name) do
    root = bytes |> utf8() |> parse()
    all = flatten(root, [], [])
    by_id = for e <- all, e.id, into: %{}, do: {e.id, e}

    participants = of(all, "participant")
    pool = for p <- participants, p.attrs["processRef"], into: %{}, do: {p.attrs["processRef"], p.attrs["name"]}

    # a reference to a data object or store is that object, where the file has it
    same =
      for e <- all,
          e.tag in ~w(dataObjectReference dataStoreReference),
          to = by_id[e.attrs["dataObjectRef"] || e.attrs["dataStoreRef"]],
          into: %{},
          do: {e.id, to.id}

    called = fn e -> e.attrs["name"] end

    reference_names =
      for e <- all, to = same[e.id], n = called.(e), into: %{}, do: {to, n}

    things =
      for e <- all, e.id, kind = kind(e.tag), not Map.has_key?(same, e.id), into: %{} do
        label =
          [called.(e), reference_names[e.id], if(e.tag == "process", do: pool[e.id]), kind]
          |> Enum.find_value(&if((t = line(&1)) != "", do: t))

        {e.id,
         %{
           "type" => kind,
           "key" => name <> "#" <> Input.text(e.id, 500),
           "name" => label,
           "props" =>
             Input.props([
               {"about", documentation(e)},
               {"event", events(e)},
               {"interrupting", if("false" in [e.attrs["cancelActivity"], e.attrs["isInterrupting"]], do: false)},
               {"repeats", repeats(e)},
               {"calledElement", if(e.tag == "callActivity", do: line(e.attrs["calledElement"]))}
             ])
         }}
      end

    at = fn id ->
      id = id && local(id)

      if thing = things[same[id] || id], do: [thing["type"], thing["key"]]
    end

    link = fn a, relation, b, props ->
      if a && b,
        do: [%{"source" => a, "relation" => relation, "target" => b, "props" => props}],
        else: []
    end

    defaults = for e <- all, d = e.attrs["default"], into: MapSet.new(), do: d

    structure =
      Enum.flat_map(all, fn e ->
        me = at.(e.id)

        cond do
          e.tag in @nodes ->
            link.(me, "part_of", at.(holder(e)), %{}) ++
              link.(me, "attached_to", at.(e.attrs["attachedToRef"]), %{}) ++
              link.(me, "called_element", at.(e.attrs["calledElement"]), %{}) ++
              for(
                a <- e.children,
                a.tag == "dataInputAssociation",
                s <- of(a.children, "sourceRef"),
                l <- link.(me, "data_input_association", at.(s.text), %{}),
                do: l
              ) ++
              for(
                a <- e.children,
                a.tag == "dataOutputAssociation",
                t <- of(a.children, "targetRef"),
                l <- link.(me, "data_output_association", at.(t.text), %{}),
                do: l
              )

          e.tag == "lane" ->
            link.(me, "part_of", at.(holder(e)), %{}) ++
              for(r <- of(e.children, "flowNodeRef"), l <- link.(at.(String.trim(r.text)), "part_of", me, %{}), do: l)

          e.tag in ~w(dataObject dataStoreReference dataStore dataObjectReference) ->
            link.(me, "part_of", at.(holder(e)), %{})

          e.tag == "participant" ->
            link.(me, "process_ref", at.(e.attrs["processRef"]), %{})

          e.tag == "messageFlow" ->
            link.(
              at.(e.attrs["sourceRef"]),
              "message_flow",
              at.(e.attrs["targetRef"]),
              Input.props([{"name", line(e.attrs["name"])}])
            )

          true ->
            []
        end
      end)

    flows =
      for e <- of(all, "sequenceFlow"),
          from = at.(e.attrs["sourceRef"]),
          to = at.(e.attrs["targetRef"]),
          do: %{
            from: from,
            to: to,
            holder: e.path,
            default: e.id in defaults,
            condition:
              e.children |> of("conditionExpression") |> Enum.map_join(" ", &line(&1.text)) |> Input.text(1_000),
            name: line(e.attrs["name"])
          }

    # two flows between the same two are one link, with both conditions
    sequence =
      flows
      |> Enum.group_by(&{&1.from, &1.to})
      |> Enum.map(fn {{from, to}, same} ->
        join = fn field ->
          same |> Enum.map(& &1[field]) |> Enum.reject(&(&1 == "")) |> Enum.uniq() |> Enum.join("; or ")
        end

        condition = join.(:condition)
        named = join.(:name)

        %{
          "source" => from,
          "relation" => "sequence_flow",
          "target" => to,
          # said also when there is none, so that one that was taken out does not stay
          "props" => %{
            "condition" => if(condition != "", do: condition),
            "name" => if(named != "", do: named),
            "default" => Enum.any?(same, & &1.default)
          }
        }
      end)

    %{
      "origin" => "bpmn",
      "under" => name <> "#",
      "nodes" => things |> Map.values() |> Enum.sort_by(& &1["key"]),
      "edges" =>
        Enum.uniq_by(structure, &Map.take(&1, ~w(source relation target))) ++
          Enum.sort_by(sequence, &{&1["source"], &1["target"]}),
      "documents" => documents(things, flows),
      "say" =>
        Input.say([
          {"left out",
           for(e <- all, e.tag not in @read, not String.ends_with?(e.tag, ["Definition", "Characteristics"]), do: e.tag)}
        ])
    }
  end

  ## The XML

  # Saxy reads only UTF-8; some tools write Latin-1, and say so in the first line
  @latin1 ~r/\A(<\?xml[^>]*encoding=["'])(ISO-8859-1|Latin1)(["'])/i

  defp utf8(bytes) do
    text =
      if bytes =~ @latin1,
        do: Regex.replace(@latin1, :unicode.characters_to_binary(bytes, :latin1), "\\1UTF-8\\3"),
        else: String.trim_leading(bytes, "\uFEFF")

    if String.valid?(text), do: text, else: raise("the file is not UTF-8")
  end

  defp parse(text) do
    if text =~ "<!DOCTYPE" or text =~ "<!ENTITY",
      do: raise("the file has a DTD, which BPMN does not need: it is not read")

    case Saxy.SimpleForm.parse_string(text) do
      {:ok, root} ->
        {tree, _} = element(root, %{}, 0, 0)

        if tree == nil or tree.tag != "definitions",
          do: raise("not BPMN 2.0: it does not begin with definitions of #{@bpmn}")

        tree

      {:error, e} ->
        raise "not XML: #{e |> Exception.message() |> String.slice(0, 200)}"
    end
  end

  # the elements of BPMN's namespace, each by its local name; others, such as the drawing and a tool's own, are left
  defp element({_, _, _}, _, depth, _) when depth > @deep, do: raise("the XML is nested too deeply")
  defp element(_, _, _, n) when n >= @elements, do: raise("there are more than #{@elements} elements in it")

  defp element({tag, attrs, children}, ns, depth, n) do
    ns =
      Enum.reduce(attrs, ns, fn
        {"xmlns", uri}, ns -> Map.put(ns, "", uri)
        {"xmlns:" <> prefix, uri}, ns -> Map.put(ns, prefix, uri)
        _, ns -> ns
      end)

    {prefix, local} =
      case String.split(tag, ":", parts: 2) do
        [local] -> {"", local}
        [prefix, local] -> {prefix, local}
      end

    if ns[prefix] == @bpmn do
      {kids, n} =
        Enum.map_reduce(children, n + 1, fn
          {_, _, _} = child, n -> element(child, ns, depth + 1, n)
          _, n -> {nil, n}
        end)

      attrs = Map.new(attrs)

      {%{
         tag: local,
         id: attrs["id"],
         attrs: attrs,
         children: Enum.reject(kids, &is_nil/1),
         text: children |> Enum.filter(&is_binary/1) |> IO.iodata_to_binary()
       }, n}
    else
      {nil, n + 1}
    end
  end

  # every element, with what it is in: the nearest first
  defp flatten(element, path, found) do
    found = [Map.put(element, :path, path) | found]
    inside = [{element.tag, element.id} | path]
    Enum.reduce(element.children, found, &flatten(&1, inside, &2))
  end

  defp of(elements, tag), do: elements |> Enum.filter(&(&1.tag == tag)) |> Enum.reverse()

  # the process, sub-process or lane that holds it
  defp holder(e) do
    Enum.find_value(e.path, fn {tag, id} -> if tag in @containers or tag == "lane", do: id end)
  end

  # `ref` as a QName: without its prefix
  defp local(ref), do: ref |> String.split(":") |> List.last()

  defp kind(tag) when tag in @tasks or tag in @events or tag in @gateways, do: upfirst(tag)
  defp kind(tag) when tag in ~w(subProcess transaction adHocSubProcess), do: "SubProcess"
  defp kind(tag) when tag in ~w(process participant lane callActivity), do: upfirst(tag)
  defp kind(tag) when tag in ~w(dataObject dataObjectReference), do: "DataObject"
  defp kind(tag) when tag in ~w(dataStore dataStoreReference), do: "DataStore"
  defp kind(_), do: nil

  defp upfirst(<<c, rest::binary>>), do: String.upcase(<<c>>) <> rest

  defp line(nil), do: ""
  defp line(text), do: text |> Input.text(2_000) |> String.split() |> Enum.join(" ")

  defp documentation(e),
    do:
      e.children
      |> Enum.filter(&(&1.tag == "documentation"))
      |> Enum.map_join("\n", &String.trim(&1.text))
      |> Input.text()

  # what kind of event it is, by its definitions: `timer`, `message`
  defp events(e) do
    e.children
    |> Enum.filter(&String.ends_with?(&1.tag, "EventDefinition"))
    |> Enum.map_join(", ", &String.replace_suffix(&1.tag, "EventDefinition", ""))
  end

  defp repeats(e) do
    Enum.find_value(e.children, fn
      %{tag: "standardLoopCharacteristics"} -> "in a loop"
      %{tag: "multiInstanceLoopCharacteristics", attrs: %{"isSequential" => "true"}} -> "for each, one after another"
      %{tag: "multiInstanceLoopCharacteristics"} -> "for each, at once"
      _ -> nil
    end)
  end

  ## In words

  # what follows what in each process, and what each thing says of itself
  defp documents(things, flows) do
    by_key = Map.new(Map.values(things), &{&1["key"], &1})
    name = fn [_, key] -> by_key[key]["name"] end

    processes =
      for {id, %{"type" => "Process"} = p} <- things do
        said =
          for f <- flows, Enum.any?(f.holder, &(elem(&1, 1) == id)) do
            when_ =
              cond do
                f.condition != "" -> ", when #{f.condition}"
                f.default -> ", when nothing else holds"
                f.name != "" -> ", when #{f.name}"
                true -> ""
              end

            "After #{name.(f.from)} comes #{name.(f.to)}#{when_}."
          end

        text = Enum.join(Enum.reject([p["props"]["about"] | Enum.reverse(said)], &is_nil/1), "\n")
        {p, text}
      end

    said = for {_, %{"type" => t, "props" => %{"about" => about}} = thing} <- things, t != "Process", do: {thing, about}

    for {thing, text} <- Enum.sort_by(processes ++ said, &elem(&1, 0)["key"]), text != "" do
      %{"uri" => thing["key"], "title" => thing["name"], "text" => text, "about" => [thing["type"], thing["key"]]}
    end
  end
end
