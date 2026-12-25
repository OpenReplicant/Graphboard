defmodule Graphboard.Web.Known do
  @moduledoc """
  Beside a thing on the page: what is expected of it and how that stands (`Graphboard.Expectation`), what was learned that concerns it
  (`Graphboard.World`), and where sources say different things of it (`Graphboard.Belief`). Each is closed until it is asked for, and
  what there is nothing of is not there. All is read as whoever looks.
  """
  use Phoenix.Component
  alias Graphboard.{Belief, DB, Expectation, World}
  alias Phoenix.LiveView.JS

  @doc "What there is of the thing `node` (a row with its `id`, `type`, `key` and `board`) for the principal `me`, or `nil` when there is nothing."
  def read(me, node) do
    {:ok, known} =
      DB.as(me, fn ->
        %{expected: Expectation.of_thing(node), learned: World.of_thing(node), disputed: Belief.of_thing(node)}
      end)

    learned = known.learned

    if known.expected != [] or known.disputed != nil or Enum.any?(Map.values(learned), &(&1 != [])),
      do: known
  end

  attr :known, :map, required: true
  attr :id, :string, required: true, doc: "of the thing"

  def section(assigns) do
    ~H"""
    <section id="known" aria-label="What is expected, learned and disputed">
      <.part :if={@known.expected != []} id={"expected-#{@id}"} title="Expected" count={length(@known.expected)} note={amiss(@known.expected)}>
        <ul>
          <li :for={e <- @known.expected}>
            {e["name"]}: <b class={e["state"] in ["late", "missing"] && "wrong"}>{state(e["state"])}</b>
            <span class="quiet">{days(e)}</span>
          </li>
        </ul>
      </.part>

      <.part :if={Enum.any?(Map.values(@known.learned), &(&1 != []))} id={"learned-#{@id}"} title="Learned" count={length(@known.learned["waiting"])} note={@known.learned["waiting"] != [] && "to check"}>
        <ul>
          <li :for={l <- @known.learned["waiting"]} id={"learned-link-#{l["id"]}"}>
            <.name id={l["source"]} name={l["source_name"]} here={@id} />
            {words(l["relation"])}
            <.name id={l["target"]} name={l["target_name"]} here={@id} />
            <div class="quiet">Learned, not confirmed{if l["seen"], do: ": it followed #{l["seen"]} of #{l["of"]} times"}.</div>
            <button :if={l["write"]} class="do" phx-click="confirm" phx-value-link={l["id"]} aria-label={"Yes, #{l["source_name"]} #{words(l["relation"])} #{l["target_name"]}"}>Yes, it is so</button>
          </li>
          <li :for={d <- Enum.map(@known.learned["doubtful"], &as_link/1)}>
            <.name id={d.from} name={d.from_name} here={@id} />
            {Enum.map_join(d.relations, " or ", &words/1)}
            <.name id={d.to} name={d.to_name} here={@id} />
            <div class="quiet">What this link promises never came, in {d.looked} looks.</div>
          </li>
          <li :for={s <- @known.learned["scores"]} class="quiet">
            Rule “{s["name"]}”, on this whole board: {s["held"]} of {s["settled"]} predictions held (Brier score {Float.round(s["brier"], 2)}; 0 is best).
          </li>
        </ul>
      </.part>

      <.part :if={@known.disputed} id={"disputed-#{@id}"} title="Sources disagree" count={length(@known.disputed["said"])} note={Enum.any?(@known.disputed["said"], &(not &1["settled"])) && "not settled"}>
        <p class="quiet">{how(@known.disputed["how"]["resolve"])}</p>
        <div :for={d <- @known.disputed["said"]}>
          <h4>{String.replace(d["property"], "_", " ")}</h4>
          <p :if={not d["settled"]} class="quiet">
            Not settled: the two best are too close.
            <a :if={d["question"]} href="#" phx-click="open" phx-value-id={d["question"]}>The question</a>
          </p>
          <ul>
            <li :for={a <- d["answers"]}>
              <b>{a["value"]}</b>
              <span class="quiet">{if a["wins"] and d["settled"], do: "believed, ", else: ""}{round(a["p"] * 100)} %</span>
              <div :for={s <- a["by"]} class="quiet">
                {s["name"]}, {day(s["at"])}{if s["trust"], do: ", trusted #{round(s["trust"] * 100)} %"}{if s["sure"] && s["sure"] < 1, do: ", #{round(s["sure"] * 100)} % sure"}{if s["evidence"], do: ", from #{s["evidence"]}"}
              </div>
            </li>
          </ul>
        </div>
      </.part>
    </section>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :count, :integer, required: true
  attr :note, :any, default: nil
  slot :inner_block, required: true

  # closed at first, and left as the reader has it when the page is drawn again
  defp part(assigns) do
    ~H"""
    <details id={@id} phx-mounted={JS.ignore_attributes("open")}>
      <summary>{@title}<span :if={@count > 0} class="count">{@count}</span><span :if={@note} class="wrong">{@note}</span></summary>
      {render_slot(@inner_block)}
    </details>
    """
  end

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :here, :string, required: true

  # another thing can be followed to; the one that is open is only named
  defp name(assigns) do
    ~H"""
    <b :if={@id == @here}>{@name}</b><a :if={@id != @here} href="#" phx-click="open" phx-value-id={@id}>{@name}</a>
    """
  end

  # a rule goes over a link against its direction (`in`): what is done to its target is expected of its source
  defp as_link(%{"way" => way} = d) do
    ends = [{d["source_id"], d["source"]}, {d["target_id"], d["target"]}]
    [{from, from_name}, {to, to_name}] = if way == "out", do: ends, else: Enum.reverse(ends)
    %{from: from, from_name: from_name, to: to, to_name: to_name, relations: d["links"], looked: d["looked"]}
  end

  defp amiss(expected) do
    found = for s <- ["late", "missing"], n = Enum.count(expected, &(&1["state"] == s)), n > 0, do: "#{n} #{s}"
    if found != [], do: Enum.join(found, ", ")
  end

  defp state("met_late"), do: "met, late"
  defp state("unreadable"), do: "a day is not understood"
  defp state("undated"), do: "no day to begin from"
  defp state(state), do: state

  defp days(%{"state" => "late", "due" => %Date{} = due}), do: "was due #{day(due)}"
  defp days(%{"state" => "waiting", "due" => %Date{} = due}), do: "until #{day(due)}"
  defp days(%{"state" => "met" <> _, "done_on" => %Date{} = done}), do: "on #{day(done)}"
  defp days(_), do: nil

  # a day, or a moment as the database writes it in JSON
  defp day(%Date{} = d), do: Calendar.strftime(d, "%-d %b %Y")
  defp day(%DateTime{} = at), do: at |> DateTime.to_date() |> day()
  defp day(text) when is_binary(text), do: text |> String.slice(0, 10) |> Date.from_iso8601!() |> day()

  defp how("newest"), do: "This board believes the last word."
  defp how("trusted"), do: "This board believes the most trusted source."
  defp how("weighed"), do: "This board weighs all that is said, each source by how far it is trusted."

  defp words(name), do: name |> String.replace("_", " ") |> String.downcase()
end
