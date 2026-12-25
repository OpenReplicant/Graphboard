defmodule Graphboard.Source.Folder.Calendar do
  @moduledoc """
  The events of a calendar file (.ics, RFC 5545): what each is called, when and where it is, who calls it and who is asked. A repeating
  event is told as its rule and **never unrolled**, so one that goes on for ever is one event like any other. A time is as the file writes it:
  with `+00:00` where it is UTC, with the name of its time zone beside it where it has one, and with neither where the file gives neither.
  Times are not moved from one zone to another, and the file's own rules for a zone are not read. To-dos, journals, free and busy times and
  alarms are not read. No model.
  """
  alias Graphboard.Source.Folder.{Lines, Mail}

  @events 5_000
  @people 200
  @dates 20
  @changes 50
  @description 20_000
  @deep 10

  @days %{
    "MO" => "Monday",
    "TU" => "Tuesday",
    "WE" => "Wednesday",
    "TH" => "Thursday",
    "FR" => "Friday",
    "SA" => "Saturday",
    "SU" => "Sunday"
  }
  @every %{
    "SECONDLY" => "second",
    "MINUTELY" => "minute",
    "HOURLY" => "hour",
    "DAILY" => "day",
    "WEEKLY" => "week",
    "MONTHLY" => "month",
    "YEARLY" => "year"
  }

  @doc "`{:ok, events, left}` or `{:error, why}`."
  def read(bytes) do
    with {:ok, lines, left} <- Lines.read(bytes),
         true <- Enum.any?(lines, &begins?(&1, "VCALENDAR")) || {:error, "it is broken, or not a calendar"},
         {:ok, found, other, open?} <- components(lines, [], nil, [], %{}) do
      {events, more} = found |> gathered() |> Enum.split(@events)

      # one that was cut here has no end for that reason
      left =
        left ++
          if(more != [], do: ["only the first #{@events} of #{@events + length(more)} events are read"], else: []) ++
          for({kind, n} <- Enum.sort(other), do: "#{n} #{kind} are not read") ++
          if(open? and not Enum.any?(left, &(&1 =~ "lines are read")), do: ["it breaks off before its end"], else: [])

      built = Enum.map(events, &event/1)
      {:ok, Enum.map(built, &elem(&1, 0)), Enum.uniq(left ++ Enum.flat_map(built, &elem(&1, 1)))}
    end
  end

  @doc """
  What stands for the events of the file with the key `file` in the graph: `%{things, links, documents, people, text}`. `people` are those
  in them, each `%{name, address}`.
  """
  def stated(events, file) do
    {events, _} =
      Enum.map_reduce(events, %{}, fn e, seen ->
        own = key(e.uid || "#{e.summary} #{e.start}")
        times = Map.get(seen, own, 0) + 1
        {Map.put(e, :key, "#{file}##{own}#{if times > 1, do: " (#{times})"}"), Map.put(seen, own, times)}
      end)

    %{
      things: Enum.map(events, &thing/1),
      links:
        for(
          e <- events,
          link <-
            [%{"source" => ["Event", e.key], "relation" => "part_of", "target" => ["Paper", file]}] ++
              for(
                %{address: a} <- List.wrap(e.organiser),
                a != nil,
                do: %{"source" => ["Event", e.key], "relation" => "organised_by", "target" => ["Author", a]}
              ) ++
              for(
                %{address: a} = p <- e.attendees,
                a != nil,
                do: %{
                  "source" => ["Event", e.key],
                  "relation" => "attended_by",
                  "target" => ["Author", a],
                  "props" => %{"answer" => p.answer, "role" => p.role}
                }
              ),
          do: link
        ),
      documents:
        for(
          e <- events,
          do: %{
            "uri" => e.key,
            "title" => name(e),
            "text" => text(e),
            "about" => ["Event", e.key],
            "said_at" => e.modified
          }
        ),
      people: for(e <- events, p <- List.wrap(e.organiser) ++ e.attendees, p.address != nil, do: p),
      text: Enum.join(["#{length(events)} events." | Enum.map(events, &"- #{name(&1)}")], "\n")
    }
  end

  defp key(uid) do
    uid = String.replace(uid, ~r/[\s\x00-\x1F\x7F]+/u, " ")

    if byte_size(uid) > 200,
      do: String.slice(uid, 0, 100) <> "~" <> (:crypto.hash(:sha256, uid) |> Base.encode16() |> binary_part(0, 16)),
      else: uid
  end

  # with its day, or every "Lunch" in every paper would be taken to name this one
  defp name(e), do: "#{e.summary || "event"} (#{if e.start, do: String.slice(e.start, 0, 10), else: "no date"})"

  # every property, also where there is none: one that the file no longer states is then taken away
  defp thing(e) do
    %{
      "type" => "Event",
      "key" => e.key,
      "name" => name(e),
      "props" => %{
        "title" => e.summary,
        "start" => e.start,
        "end" => e.end,
        "time_zone" => e.zone,
        "end_time_zone" => e.end_zone,
        "all_day" => if(e.all_day, do: "yes"),
        "duration" => e.duration,
        "location" => e.location,
        "status" => e.status,
        "repeats" => e.repeats,
        "rule" => e.rule,
        "except" => listed(e.except),
        "added" => listed(e.added),
        "changed" => listed(e.changes, "; ")
      }
    }
  end

  defp listed(list, mark \\ ", ")
  defp listed([], _), do: nil
  defp listed(list, mark), do: Enum.join(list, mark)

  defp text(e) do
    who = fn
      %{name: nil, address: a} -> a
      %{name: n, address: nil} -> n
      %{name: n, address: a} -> "#{n} <#{a}>"
    end

    answered = fn p -> who.(p) <> if(p.answer, do: " (#{p.answer})", else: "") end
    zone = fn z -> if z, do: " (#{z})", else: "" end

    when_ =
      e.start &&
        e.start <>
          zone.(e.zone) <>
          if(e.end && e.end != e.start, do: " to #{e.end}#{zone.(e.end_zone)}", else: "") <>
          if(e.all_day, do: ", all day", else: "")

    head =
      for {label, value} <- [
            {"Event", e.summary},
            {"When", when_},
            {"For", e.duration},
            {"Where", e.location},
            {"Status", e.status},
            {"Repeats", e.repeats && "#{e.repeats} [#{e.rule}]"},
            {"Not on", listed(e.except)},
            {"Also on", listed(e.added)},
            {"Changed", listed(e.changes, "; ")},
            {"Organiser", e.organiser && who.(e.organiser)},
            {"Attendees", listed(Enum.map(e.attendees, answered))}
          ],
          value not in [nil, ""],
          do: "#{label}: #{value}"

    Enum.join([Enum.join(head, "\n") | List.wrap(e.description)], "\n\n")
  end

  defp begins?({"BEGIN", _, value}, kind), do: String.upcase(String.trim(value)) == kind
  defp begins?(_, _), do: false

  @other %{"VTODO" => "to-dos", "VJOURNAL" => "journal entries", "VFREEBUSY" => "times given as free or busy"}

  # `stack` are the components that are open, `event` the properties of the event that is being read
  defp components([], stack, _, events, other), do: {:ok, Enum.reverse(events), other, stack != []}

  defp components([{"BEGIN", _, kind} | rest], stack, event, events, other) do
    kind = kind |> String.trim() |> String.upcase()

    cond do
      length(stack) >= @deep ->
        {:error, "its parts are more than #{@deep} deep in one another"}

      kind == "VEVENT" and event == nil ->
        components(rest, [kind | stack], %{}, events, other)

      true ->
        other = if name = @other[kind], do: Map.update(other, name, 1, &(&1 + 1)), else: other
        components(rest, [kind | stack], event, events, other)
    end
  end

  defp components([{"END", _, _} | rest], [kind | stack], event, events, other) do
    if kind == "VEVENT" and "VEVENT" not in stack,
      do: components(rest, stack, nil, [event | events], other),
      else: components(rest, stack, event, events, other)
  end

  defp components([{name, params, value} | rest], ["VEVENT" | _] = stack, event, events, other) when event != nil,
    do: components(rest, stack, Map.update(event, name, [{params, value}], &[{params, value} | &1]), events, other)

  defp components([_ | rest], stack, event, events, other), do: components(rest, stack, event, events, other)

  # one event for each UID: what has a RECURRENCE-ID is a change to one time of it
  defp gathered(events) do
    events
    |> Enum.with_index()
    |> Enum.group_by(fn {e, i} -> first(e, "UID") || i end)
    |> Enum.sort_by(fn {_, es} -> es |> hd() |> elem(1) end)
    |> Enum.map(fn {_, es} ->
      es = Enum.map(es, &elem(&1, 0))
      {changes, main} = Enum.split_with(es, &Map.has_key?(&1, "RECURRENCE-ID"))

      case main do
        # the last word on it
        [_ | _] -> {List.last(main), changes}
        [] -> {hd(changes), tl(changes)}
      end
    end)
  end

  defp event({e, changes}) do
    start = time(e, "DTSTART")
    stop = time(e, "DTEND")
    all_day? = start != nil and start.day?
    # the end of whole days is the day after the last of them (RFC 5545, 3.6.1)
    stop = if stop != nil and all_day? and stop.day?, do: %{stop | at: day_before(stop.at, start.at)}, else: stop

    {attendees, more} = e |> all("ATTENDEE") |> Enum.split(@people)
    attendees = attendees |> Enum.map(&person/1) |> Enum.reject(&is_nil/1) |> Enum.uniq_by(&(&1.address || &1.name))
    organiser = e |> all("ORGANIZER") |> Enum.map(&person/1) |> Enum.find(& &1)
    nameless = Enum.count(List.wrap(organiser) ++ attendees, &(&1.address == nil))
    {except, more_except} = dates(e, "EXDATE")
    {added, more_added} = dates(e, "RDATE")
    rules = for {_, v} <- e |> all("RRULE") |> Enum.take(3), do: String.slice(v, 0, 300)
    description = text(e, "DESCRIPTION")

    left =
      if(start == nil, do: ["the start of some event is missing or not understood"], else: []) ++
        if(more != [], do: ["only the first #{@people} of those asked to an event are linked"], else: []) ++
        if(nameless > 0, do: ["some of those in an event have no address and are not linked"], else: []) ++
        if(more_except or more_added, do: ["only the first #{@dates} left out or added dates are told"], else: []) ++
        if(length(changes) > @changes, do: ["only the first #{@changes} changed times of an event are told"], else: []) ++
        if(description && String.length(description) > @description,
          do: ["a description is cut at #{@description} characters"],
          else: []
        )

    event = %{
      uid: first(e, "UID"),
      summary: line(text(e, "SUMMARY")),
      start: start && start.at,
      end: stop && stop.at,
      zone: start && start.zone,
      end_zone: if(stop && start && stop.zone != start.zone, do: stop.zone),
      all_day: all_day?,
      duration: line(first(e, "DURATION")),
      location: line(text(e, "LOCATION")),
      status: e |> first("STATUS") |> line() |> then(&(&1 && String.downcase(&1))),
      description: description && String.slice(description, 0, @description),
      organiser: organiser,
      attendees: attendees,
      rule: if(rules != [], do: Enum.join(rules, " and ")),
      repeats: if(rules != [], do: Enum.map_join(rules, ", and ", &in_words/1)),
      except: except,
      added: added,
      changes: changes |> Enum.take(@changes) |> Enum.map(&changed/1),
      modified: utc(e, "LAST-MODIFIED") || utc(e, "CREATED")
    }

    {event, left}
  end

  defp changed(e) do
    was = time(e, "RECURRENCE-ID")
    now = time(e, "DTSTART")

    what =
      if String.upcase(first(e, "STATUS") || "") == "CANCELLED",
        do: ["cancelled"],
        else:
          Enum.reject(
            [
              now && (!was || now.at != was.at) && "moved to #{now.at}",
              (s = line(text(e, "SUMMARY"))) && "called #{s}",
              (l = line(text(e, "LOCATION"))) && "at #{l}"
            ],
            &(!&1)
          )

    "the one of #{(was && was.at) || "a time that is not understood"}: #{Enum.join(what, ", ")}"
  end

  defp all(e, name), do: e |> Map.get(name, []) |> Enum.reverse()
  defp first(e, name), do: with([{_, v} | _] <- all(e, name), do: v, else: (_ -> nil))
  defp text(e, name), do: with(v when v != nil <- first(e, name), do: v |> Lines.unescape() |> String.trim() |> some())
  defp some(""), do: nil
  defp some(text), do: text

  defp line(nil), do: nil
  defp line(text), do: text |> String.replace(~r/\s+/u, " ") |> String.trim() |> String.slice(0, 300) |> some()

  defp dates(e, name) do
    found =
      for {params, value} <- all(e, name),
          one <- String.split(value, ",", parts: @dates + 2),
          # a period is a time and how long it is
          t = one(one |> String.split("/") |> hd(), params),
          do: t.at

    {Enum.take(found, @dates), length(found) > @dates}
  end

  defp time(e, name), do: with([{params, value} | _] <- all(e, name), do: one(value, params), else: (_ -> nil))

  # `%{at:, zone:, day?:}`: 20261225, or 20261225T100000, or with a Z
  defp one(value, params) do
    case Regex.run(~r/\A(\d{4})(\d\d)(\d\d)(?:T(\d\d)(\d\d)(\d\d)(Z)?)?\z/i, String.trim(value)) do
      [_, y, m, d | time] ->
        with {:ok, date} <- Date.from_iso8601("#{y}-#{m}-#{d}"),
             true <- date.year >= 1900,
             {:ok, clock} <- clock(time) do
          zone = if time != [] and length(time) == 3, do: line(params["TZID"])
          %{at: Date.to_iso8601(date) <> clock, zone: zone, day?: time == []}
        else
          _ -> nil
        end

      nil ->
        nil
    end
  end

  defp clock([]), do: {:ok, ""}

  defp clock([h, m, s | z]) do
    # a second of 60 is a leap second
    with {:ok, _} <- Time.from_iso8601("#{h}:#{m}:#{min(s, "59")}"),
         do: {:ok, "T#{h}:#{m}:#{min(s, "59")}" <> if(z == [], do: "", else: "+00:00")}
  end

  defp utc(e, name),
    do: with(%{at: at} <- time(e, name), true <- String.ends_with?(at, "+00:00"), do: at, else: (_ -> nil))

  defp day_before(stop, start) do
    last = stop |> Date.from_iso8601!() |> Date.add(-1) |> Date.to_iso8601()
    max(last, start)
  end

  # ORGANIZER and ATTENDEE: a calendar address, most often mailto:
  defp person({params, value}) do
    address =
      case Regex.run(~r/\Amailto:(.*)\z/i, String.trim(value)) do
        [_, a] -> Mail.address(a)
        nil -> Mail.address(params["EMAIL"] || "")
      end

    name = line(params["CN"])
    name = if name && String.downcase(name) != address, do: String.slice(name, 0, 200)

    if name || address do
      said = fn p -> params[p] |> line() |> then(&(&1 && String.downcase(&1))) end
      %{name: name, address: address, answer: said.("PARTSTAT"), role: said.("ROLE")}
    end
  end

  @doc "A rule of repeating (RFC 5545, 3.3.10) in words. What the words do not cover is in the rule, which stands beside them."
  def in_words(rule) do
    said =
      for part <- String.split(rule, ";"), [k, v] <- [String.split(part, "=", parts: 2)], into: %{} do
        {String.upcase(k), String.upcase(v)}
      end

    every = @every[said["FREQ"]]

    every =
      cond do
        every == nil -> "as its rule says"
        said["INTERVAL"] in [nil, "1"] -> "every #{every}"
        true -> "every #{said["INTERVAL"]} #{every}s"
      end

    on =
      case said["BYDAY"] do
        nil ->
          ""

        days ->
          " on " <>
            (days
             |> String.split(",")
             |> Enum.map_join(", ", fn d ->
               case Regex.run(~r/\A([+-]?\d+)?([A-Z]{2})\z/, d) do
                 [_, "", day] -> @days[day] || d
                 [_, "-1", day] -> "the last #{@days[day] || day}"
                 [_, n, day] -> "#{@days[day] || day} number #{String.trim_leading(n, "+")}"
                 [_, day] -> @days[day] || d
                 nil -> d
               end
             end))
      end

    dates = if d = said["BYMONTHDAY"], do: " on day #{String.replace(d, ",", ", ")} of the month", else: ""
    months = if m = said["BYMONTH"], do: " in month #{String.replace(m, ",", ", ")}", else: ""

    until =
      cond do
        n = said["COUNT"] -> ", #{n} times"
        u = said["UNTIL"] -> ", until #{(one(u, %{}) || %{at: u}).at}"
        true -> ", with no end"
      end

    more? = Enum.any?(Map.keys(said), &(&1 in ~w(BYSETPOS BYWEEKNO BYYEARDAY BYHOUR BYMINUTE BYSECOND)))
    every <> on <> dates <> months <> until <> if(more?, do: " (there is more in the rule)", else: "")
  end
end
