defmodule Graphboard.Source.Folder.Mail do
  @moduledoc """
  A saved mail (.eml): who it is from, to whom, when, about what, and what it says. Read as RFC 5322 (the message, its dates and
  addresses), RFC 2045 and 2046 (MIME: its parts and how they are encoded), RFC 2047 and 2231 (words and file names that are not
  ASCII), RFC 2183 (what is an attachment) and RFC 6532 (headers in UTF-8). No model.

  Of the parts, the text is read: the plain one where a mail has the same in two forms, else the HTML one
  (`Graphboard.Source.Folder.Html`). Attachments, attached mails too, are named and not read. Signatures are not checked, and
  what is encrypted is not read. The character sets are UTF-8, US-ASCII, ISO-8859-1 and -15, Windows-1252 and UTF-16; text in
  another is not read, and is said so.
  """
  alias Graphboard.Source.Folder.Html

  # what strangers write has limits: of headers, of parts in parts, of parts side by side, and of those a mail is sent to
  @head 500_000
  @deep 10
  @parts 200
  @recipients 200
  @named 20

  @months ~w(jan feb mar apr may jun jul aug sep oct nov dec)
  @zones %{
    "ut" => "+0000",
    "gmt" => "+0000",
    "est" => "-0500",
    "edt" => "-0400",
    "cst" => "-0600",
    "cdt" => "-0500",
    "mst" => "-0700",
    "mdt" => "-0600",
    "pst" => "-0800",
    "pdt" => "-0700"
  }

  # where Windows-1252 has marks and ISO-8859-1 has nothing that is written
  @windows Map.new(
             Enum.zip(
               [0x80, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8A, 0x8B, 0x8C, 0x8E] ++
                 [0x91, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9A, 0x9B, 0x9C, 0x9E, 0x9F],
               String.to_charlist("€‚ƒ„…†‡ˆ‰Š‹ŒŽ‘’“”•–—˜™š›œžŸ")
             )
           )
  @latin9 %{0xA4 => ?€, 0xA6 => ?Š, 0xA8 => ?š, 0xB4 => ?Ž, 0xB8 => ?ž, 0xBC => ?Œ, 0xBD => ?œ, 0xBE => ?Ÿ}

  @doc """
  `{:mail, what}` or `{:error, why}`, from the bytes of the file. `what` has `from` and `to`, each `%{name, address, as}` (name or
  address may be nil), `id` (its Message-ID), `replies` (the ids of what it answers, the nearest first), `subject`, `day` and `at` (nil when not said or not understood), `text`, and `left`: what was not read.
  """
  def read(<<0xD0, 0xCF, _::binary>>), do: {:error, "it is an Outlook mail (.msg) under another name, or locked"}

  def read(bytes) do
    with {:ok, head, body} <- split(skip_mbox(:binary.replace(bytes, "\r\n", "\n", [:global]))),
         {:ok, fields} <- fields(head),
         true <- (is_map_key(fields, "from") or is_map_key(fields, "date")) || :no do
      message(fields, body)
    else
      {:error, why} -> {:error, why}
      :no -> {:error, "it is broken, or not a mail: it has no From and no Date"}
    end
  end

  # some programs keep the line that a mailbox file begins each message with
  defp skip_mbox("From " <> rest), do: rest |> :binary.split("\n") |> Enum.at(1, "")
  defp skip_mbox(bytes), do: bytes

  # the headers end at the first empty line
  defp split("\n" <> body), do: {:ok, "", body}

  defp split(bytes) do
    {head, body} =
      case :binary.split(bytes, "\n\n") do
        [head, body] -> {head, body}
        [head] -> {head, ""}
      end

    if byte_size(head) > @head,
      do: {:error, "its headers are more than #{div(@head, 1000)} KB"},
      else: {:ok, head, body}
  end

  # `%{name in small letters => [value]}`, in the order they are written
  defp fields(head) do
    lines =
      head
      |> utf8()
      |> tidy()
      |> String.replace(~r/\n(?=[ \t])/, "")
      |> String.split("\n", trim: true)
      |> Enum.map(&Regex.run(~r/\A([!-9;-~]+)[ \t]*:(.*)\z/su, &1))

    case lines do
      [[_ | _] | _] ->
        {:ok, Enum.group_by(Enum.filter(lines, & &1), &String.downcase(Enum.at(&1, 1)), &String.trim(Enum.at(&1, 2)))}

      _ ->
        {:error, "it is broken, or not a mail: it does not begin with a header such as From:"}
    end
  end

  defp field(fields, name), do: fields |> Map.get(name, []) |> List.first()

  defp message(fields, body) do
    from = people(fields, "from", "from")
    to = Enum.flat_map(~w(to cc bcc), &people(fields, &1, &1)) |> Enum.uniq_by(&{&1.address || &1.name})
    {subject, unknown} = words(field(fields, "subject") || "")
    subject = line(subject)
    date = field(fields, "date")
    at = date && at(date)

    found = entity(fields, body, "text/plain", 0)
    attached = Enum.uniq(found.attached)

    head =
      for {label, value} <- [
            {"From", shown(from)},
            {"To", shown(Enum.filter(to, &(&1.as == "to")))},
            {"Cc", shown(Enum.filter(to, &(&1.as == "cc")))},
            {"Bcc", shown(Enum.filter(to, &(&1.as == "bcc")))},
            {"Date", at && elem(at, 0)},
            {"Subject", subject},
            {"Attached", named(attached)}
          ],
          value not in [nil, ""],
          do: "#{label}: #{value}"

    nameless = fn people -> Enum.count(people, &(&1.address == nil)) end

    left =
      Enum.uniq(found.left ++ Enum.map(unknown, &"text in its subject in #{&1} is not read")) ++
        if(attached != [], do: ["its attachments are not read: #{named(attached)}"], else: []) ++
        if(date && !at, do: ["its date is not understood"], else: []) ++
        if(nameless.(from) > 0, do: ["its sender has no address"], else: []) ++
        if((n = nameless.(to)) > 0, do: ["#{n} of those it is to have no address"], else: []) ++
        if(length(from) > @recipients,
          do: ["only the first #{@recipients} of #{length(from)} it is from are linked"],
          else: []
        ) ++
        if(length(to) > @recipients,
          do: ["only the first #{@recipients} of #{length(to)} it is to are linked"],
          else: []
        )

    {:mail,
     %{
       id: fields |> ids("message-id") |> List.first(),
       replies: replies(fields),
       from: Enum.take(from, @recipients),
       to: Enum.take(to, @recipients),
       subject: if(subject != "", do: subject),
       day: at && elem(at, 0),
       at: at && elem(at, 1),
       text: tidy(Enum.join([Enum.join(head, "\n") | found.text], "\n\n")),
       left: left
     }}
  end

  # what a mail answers (RFC 5322, 3.6.4): the mail that In-Reply-To names, and else the nearest of those that References names
  defp replies(fields) do
    Enum.uniq(ids(fields, "in-reply-to") ++ (fields |> ids("references") |> Enum.reverse() |> Enum.take(@parts)))
  end

  defp ids(fields, name),
    do: for([id] <- Regex.scan(~r/<[^<>\s]{1,300}>/u, fields |> Map.get(name, []) |> Enum.join(" ")), do: id)

  defp shown(people) do
    Enum.map_join(people, ", ", fn
      %{name: nil, address: a} -> a
      %{name: n, address: nil} -> n
      %{name: n, address: a} -> "#{n} <#{a}>"
    end)
  end

  defp named(names) do
    {some, rest} = Enum.split(names, @named)
    Enum.join(some, ", ") <> if(rest == [], do: "", else: " and #{length(rest)} more")
  end

  defp line(text), do: text |> tidy() |> String.replace(~r/\s+/u, " ") |> String.trim() |> String.slice(0, 300)

  defp tidy(text), do: text |> String.replace_invalid() |> String.replace(~r/[\x00-\x08\x0B\x0E-\x1F\x7F]/, "")

  ## Addresses (RFC 5322, 3.4): a list of `Name <address>`, `address (Name)` and groups `Name: ...;`

  defp people(fields, name, as) do
    fields
    |> Map.get(name, [])
    |> Enum.flat_map(&(&1 |> lex([]) |> mailboxes([], nil, [])))
    |> Enum.map(&Map.put(&1, :as, as))
  end

  defp lex("", done), do: Enum.reverse(done)
  defp lex("\"" <> rest, done), do: enclosed(rest, ?", 1, [], done, :quoted)
  defp lex("(" <> rest, done), do: enclosed(rest, ?), 1, [], done, :comment)
  defp lex(<<c, rest::binary>>, done) when c in ~c"<>,;:", do: lex(rest, [<<c>> | done])
  defp lex(<<c, rest::binary>>, done) when c in ~c" \t", do: lex(rest, [:space | done])

  defp lex(text, done) do
    [atom] = Regex.run(~r/\A[^"(<>,;: \t]+/, text)
    lex(binary_part(text, byte_size(atom), byte_size(text) - byte_size(atom)), [{:atom, atom} | done])
  end

  # a quoted string, or a comment, which may hold comments
  defp enclosed("", _, _, text, done, kind), do: lex("", [{kind, IO.iodata_to_binary(text)} | done])
  defp enclosed(<<?\\, c, rest::binary>>, e, d, text, done, kind), do: enclosed(rest, e, d, [text, c], done, kind)

  defp enclosed(<<c, rest::binary>>, c, 1, text, done, kind),
    do: lex(rest, [{kind, IO.iodata_to_binary(text)} | done])

  defp enclosed(<<c, rest::binary>>, c, d, text, done, kind), do: enclosed(rest, c, d - 1, [text, c], done, kind)
  defp enclosed("(" <> rest, ?), d, text, done, kind), do: enclosed(rest, ?), d + 1, [text, ?(], done, kind)
  defp enclosed(<<c, rest::binary>>, e, d, text, done, kind), do: enclosed(rest, e, d, [text, c], done, kind)

  # `now` is the tokens of the mailbox that is being read, newest first, and `angle` those between < and >, when in there
  defp mailboxes([], now, angle, done), do: Enum.reverse(mailbox(now, angle) ++ done)
  defp mailboxes(["<" | rest], now, nil, done), do: mailboxes(rest, now, {:open, []}, done)

  defp mailboxes([">" | rest], now, {:open, inside}, done),
    do: mailboxes(rest, now, {:closed, Enum.reverse(inside)}, done)

  defp mailboxes([t | rest], now, {:open, inside}, done), do: mailboxes(rest, now, {:open, [t | inside]}, done)

  defp mailboxes([sep | rest], now, angle, done) when sep in [",", ";"],
    do: mailboxes(rest, [], nil, mailbox(now, angle) ++ done)

  # what stood before was the name of a group
  defp mailboxes([":" | rest], _, nil, done), do: mailboxes(rest, [], nil, done)
  defp mailboxes([t | rest], now, angle, done), do: mailboxes(rest, [t | now], angle, done)

  defp mailbox(now, angle) do
    now = Enum.reverse(now)
    comment = Enum.find_value(now, fn t -> match?({:comment, _}, t) && elem(t, 1) end)

    {name, address} =
      case angle do
        {_, inside} ->
          # a route before the address, as in old mail, says nothing now
          {phrase(now), inside |> glued() |> String.split(":") |> List.last() |> address()}

        nil ->
          case address(glued(now)) do
            nil -> {phrase(now), nil}
            found -> {"", found}
          end
      end

    name = if name == "", do: comment || "", else: name
    {name, _} = words(name)
    name = name |> line() |> String.trim("'") |> String.slice(0, 200)
    name = if name != "" and String.downcase(name) != address, do: name

    if name || address, do: [%{name: name, address: address}], else: []
  end

  defp phrase(tokens) do
    tokens
    |> Enum.map(fn
      :space -> " "
      {kind, text} when kind in [:atom, :quoted] -> text
      {:comment, _} -> " "
      mark -> mark
    end)
    |> Enum.join()
    |> String.trim()
  end

  # there may be spaces about an @ and a dot, and nowhere else: two words are not one address
  defp glued(tokens) do
    text =
      Enum.map_join(tokens, fn
        {:atom, text} -> text
        {:quoted, text} -> ~s("#{text}")
        {:comment, _} -> " "
        :space -> " "
        mark -> mark
      end)

    ~r/"[^"]*"|\s*([@.])\s*/
    |> Regex.replace(text, fn all, mark -> if mark == "", do: all, else: mark end)
    |> String.trim()
  end

  @doc "An address as it is known by, or nil where the text is not one."
  # small letters: in principle the part before the @ may tell them apart, in practice nobody's does
  def address(text) do
    if byte_size(text) <= 254 and text =~ ~r/\A("[^"]*"|[^\s@"<>(),;:]+)@[^\s@"<>(),;:]+\z/u,
      do: String.downcase(text)
  end

  ## Dates (RFC 5322, 3.3 and 4.3): `{the day where it was written, the moment with its offset}`, or nil

  defp at(text) do
    pattern =
      ~r/\A\s*(?:[a-z]+\s*,?\s*)?(\d{1,2})[\s-]+([a-z]{3})[a-z]*[\s-]+(\d{2,4})\s+(\d{1,2}):(\d\d)(?::(\d\d))?\s*([+-]\d{4}|[a-z]+)?/i

    with [_, d, month, y, h, min | more] <- Regex.run(pattern, String.replace(text, ~r/\([^()]*\)/, " ")),
         m when m != nil <- Enum.find_index(@months, &(&1 == String.downcase(month))),
         {:ok, day} <- Date.new(year(y), m + 1, String.to_integer(d)),
         true <- day.year >= 1900,
         sec = more |> Enum.at(0, "") |> then(&if(&1 == "", do: 0, else: min(String.to_integer(&1), 59))),
         {:ok, time} <- Time.new(String.to_integer(h), String.to_integer(min), sec) do
      day = Date.to_iso8601(day)
      {day, "#{day}T#{Time.to_iso8601(time)}#{offset(Enum.at(more, 1, ""))}"}
    else
      _ -> nil
    end
  end

  defp year(y) do
    n = String.to_integer(y)

    case byte_size(y) do
      2 when n < 50 -> 2000 + n
      length when length < 4 -> 1900 + n
      _ -> n
    end
  end

  # one that is not known says only that the time is that of UTC
  defp offset(<<sign, h::binary-2, m::binary-2>>) when sign in ~c"+-" do
    if h <= "14" and m < "60", do: <<sign>> <> h <> ":" <> m, else: "+00:00"
  end

  defp offset(zone) do
    case @zones[String.downcase(zone)] do
      nil -> "+00:00"
      known -> offset(known)
    end
  end

  ## The parts (RFC 2045, 2046): `%{text: [text], plain?: bool, attached: [name], left: [why]}`

  defp nothing, do: %{text: [], plain?: false, attached: [], left: []}
  defp not_read(why), do: %{nothing() | left: [why]}

  defp entity(fields, body, usual, depth) do
    {type, params} = with_params(field(fields, "content-type") || usual)
    type = if type =~ ~r{\A[^/\s]+/[^/\s]+\z}, do: type, else: "text/plain"
    {disposition, more} = with_params(field(fields, "content-disposition") || "")

    cond do
      depth > @deep ->
        not_read("parts more than #{@deep} deep in one another are not read")

      type == "multipart/encrypted" or
          (type in ["application/pkcs7-mime", "application/x-pkcs7-mime"] and params["smime-type"] != "signed-data") ->
        not_read("it is encrypted, so what it says is not read")

      type in ["application/pkcs7-mime", "application/x-pkcs7-mime"] ->
        not_read("it is signed in a way that keeps its text from being read")

      type in ["application/pgp-signature", "application/pkcs7-signature", "application/x-pkcs7-signature"] ->
        nothing()

      disposition == "attachment" and depth > 0 ->
        attachment(type, params, more)

      String.starts_with?(type, "multipart/") ->
        multipart(type, params, body, depth)

      type in ["text/plain", "text/html"] ->
        text(fields, body, type, params)

      # a picture that the HTML shows: pictures are not read in any paper
      String.starts_with?(type, "image/") and disposition != "attachment" and is_map_key(fields, "content-id") ->
        nothing()

      true ->
        attachment(type, params, more)
    end
  end

  defp attachment(type, params, more) do
    {name, _} = words(more["filename"] || params["name"] || "")
    name = line(name)
    name = if name == "", do: if(type == "message/rfc822", do: "a mail", else: "one of #{type}"), else: name
    %{nothing() | attached: [name]}
  end

  defp multipart(type, params, body, depth) do
    case parts(body, params["boundary"]) do
      nil ->
        not_read("it is broken: its parts are not where it says")

      {parts, closed?} ->
        usual = if type == "multipart/digest", do: "message/rfc822", else: "text/plain"

        found =
          for part <- Enum.take(parts, @parts) do
            with {:ok, head, body} <- split(part),
                 {:ok, fields} <- if(head == "", do: {:ok, %{}}, else: fields(head)) do
              {fields, entity(fields, body, usual, depth + 1)}
            else
              _ -> {%{}, not_read("one of its parts is broken")}
            end
          end

        short =
          if(closed?, do: [], else: ["it breaks off before its end"]) ++
            if(length(parts) > @parts, do: ["only the first #{@parts} of its parts are read"], else: [])

        joined = join(type, params, found)
        %{joined | left: joined.left ++ short}
    end
  end

  # the same in several forms: the plain text, or else the last, which is the richest
  defp join("multipart/alternative", _, found) do
    all = Enum.map(found, &elem(&1, 1))
    chosen = Enum.find(all, &(&1.plain? and &1.text != [])) || all |> Enum.reverse() |> Enum.find(&(&1.text != []))
    attached = Enum.flat_map(all, & &1.attached)

    if chosen,
      do: %{chosen | attached: attached},
      else: %{nothing() | attached: attached, left: Enum.flat_map(all, & &1.left)}
  end

  defp join(_, _, found) do
    all = Enum.map(found, &elem(&1, 1))

    %{
      text: Enum.flat_map(all, & &1.text),
      plain?: Enum.any?(all, & &1.plain?),
      attached: Enum.flat_map(all, & &1.attached),
      left: Enum.flat_map(all, & &1.left)
    }
  end

  # `{[part], closed?}`, or nil where there are none. A boundary is at the beginning of a line, and may have spaces after it
  defp parts(_, boundary) when boundary in [nil, ""], do: nil

  defp parts(body, boundary) do
    body = "\n" <> body

    marks =
      for {at, length} <- :binary.matches(body, "\n--" <> boundary),
          after_ = at + length,
          rest = binary_part(body, after_, byte_size(body) - after_),
          [line | _] = :binary.split(rest, "\n"),
          mark = String.trim_trailing(line),
          mark in ["", "--"],
          do: {at, min(after_ + byte_size(line) + 1, byte_size(body)), mark == "--"}

    {before, ending} = Enum.split_while(marks, &(not elem(&1, 2)))

    if before != [] do
      ends = Enum.map(tl(before), &elem(&1, 0)) ++ [ending |> List.first({byte_size(body)}) |> elem(0)]

      parts =
        for {{_, from, _}, to} <- Enum.zip(before, ends), do: binary_part(body, min(from, to), max(to - from, 0))

      {parts, ending != []}
    end
  end

  defp text(fields, body, type, params) do
    encoding = (field(fields, "content-transfer-encoding") || "7bit") |> String.downcase()

    case decode(body, encoding) do
      nil ->
        not_read("text encoded as #{line(encoding)} is not read")

      bytes ->
        case chars(bytes, params["charset"]) do
          nil ->
            not_read("its text in #{line(params["charset"])} is not read")

          text ->
            text = text |> String.replace("\r\n", "\n") |> tidy()
            text = if type == "text/html", do: Html.text(text), else: String.trim(text)
            %{nothing() | text: if(text == "", do: [], else: [text]), plain?: type == "text/plain"}
        end
    end
  end

  defp decode(body, encoding) when encoding in ["7bit", "8bit", "binary"], do: body
  defp decode(body, "base64"), do: base64(body)

  defp decode(body, "quoted-printable") do
    body = String.replace(body, ~r/(?<![ \t])[ \t]+(?=\n|\z)/, "")
    body |> :binary.replace("=\n", "", [:global]) |> hex("=")
  end

  defp decode(_, _), do: nil

  # as much of it as there is: what is not of the alphabet is passed over
  defp base64(text) do
    text = String.replace(text, ~r/[^A-Za-z0-9+\/]/, "")
    size = byte_size(text)
    Base.decode64!(binary_part(text, 0, if(rem(size, 4) == 1, do: size - 1, else: size)), padding: false)
  end

  defp hex(text, mark),
    do: Regex.replace(Regex.compile!(mark <> "([0-9A-Fa-f]{2})"), text, fn _, h -> <<String.to_integer(h, 16)>> end)

  # `type/subtype; name=value; ...`, with a value that is long or not ASCII put together again (RFC 2231)
  defp with_params(text) do
    [value | _] = String.split(text, ";", parts: 2)

    pieces =
      for [_, name, v] <- Regex.scan(~r/;\s*([^\s=;]+)\s*=\s*("(?:\\.|[^"\\])*"|[^;]*)/, text) do
        v =
          case String.trim(v) do
            "\"" <> quoted -> quoted |> String.replace_suffix("\"", "") |> String.replace(~r/\\(.)/s, "\\1")
            plain -> plain
          end

        case Regex.run(~r/\A([^*]+)(?:\*(\d{1,3}))?(\*)?\z/, String.downcase(name), capture: :all_but_first) do
          [name | more] -> {name, more |> Enum.at(0, "") |> number(), Enum.at(more, 1) == "*", v}
          nil -> {String.downcase(name), 0, false, v}
        end
      end

    params =
      pieces
      |> Enum.group_by(&elem(&1, 0))
      |> Map.new(fn {name, pieces} ->
        pieces = Enum.sort_by(pieces, &elem(&1, 1))

        {charset, pieces} =
          case pieces do
            [{n, i, true, first} | rest] ->
              case String.split(first, "'", parts: 3) do
                [charset, _, first] -> {charset, [{n, i, true, first} | rest]}
                _ -> {nil, pieces}
              end

            _ ->
              {nil, pieces}
          end

        bytes = Enum.map_join(pieces, fn {_, _, coded?, v} -> if coded?, do: hex(v, "%"), else: v end)
        {name, chars(bytes, charset) || utf8(bytes)}
      end)

    {value |> String.trim() |> String.downcase(), params}
  end

  defp number(""), do: 0
  defp number(text), do: String.to_integer(text)

  ## Encoded words (RFC 2047): `{the text, [character sets that are not read]}`

  @word ~r/=\?([^?\s]+)\?([bqBQ])\?([^?\n]*)\?=/
  @whole Regex.compile!("\\A" <> Regex.source(@word) <> "\\z")

  defp words(text) do
    @word
    |> Regex.split(text, include_captures: true)
    |> Enum.map(fn piece ->
      case Regex.run(@whole, piece) do
        [_, charset, how, coded] ->
          # a language may follow the character set (RFC 2231)
          charset = charset |> String.split("*") |> hd() |> String.downcase()

          bytes =
            if how in ["b", "B"], do: base64(coded), else: coded |> :binary.replace("_", " ", [:global]) |> hex("=")

          {:word, charset, bytes, piece}

        nil ->
          piece
      end
    end)
    |> joined([], [])
  end

  # between two such words space says nothing, and one character may be cut in two between them
  defp joined([], done, unknown), do: {done |> Enum.reverse() |> IO.iodata_to_binary(), Enum.uniq(unknown)}

  defp joined([{:word, charset, bytes, was}, space, {:word, charset, more, too} | rest], done, unknown)
       when is_binary(space) do
    if String.trim(space) == "",
      do: joined([{:word, charset, bytes <> more, was <> too} | rest], done, unknown),
      else: joined([space, {:word, charset, more, too} | rest], [one(charset, bytes, was) | done], unknown)
  end

  defp joined([{:word, charset, bytes, was} | rest], done, unknown) do
    rest =
      case rest do
        [space, {:word, _, _, _} = next | more] ->
          if String.trim(space) == "", do: [next | more], else: rest

        _ ->
          rest
      end

    unknown = if chars(bytes, charset), do: unknown, else: [charset | unknown]
    joined(rest, [one(charset, bytes, was) | done], unknown)
  end

  defp joined([text | rest], done, unknown), do: joined(rest, [text | done], unknown)

  defp one(charset, bytes, was), do: chars(bytes, charset) || was

  ## Character sets: the text, or nil where the set is not known here

  defp chars(bytes, charset) do
    case charset && String.downcase(charset) do
      c when c in [nil, "", "utf-8", "utf8", "us-ascii", "ascii", "ansi_x3.4-1968"] ->
        utf8(bytes)

      c when c in ["iso-8859-1", "latin1", "windows-1252", "cp1252"] ->
        latin(bytes, @windows)

      c when c in ["iso-8859-15", "latin9"] ->
        latin(bytes, @latin9)

      "utf-16" <> order when order in ["", "le", "be"] ->
        utf16(bytes, order)

      _ ->
        nil
    end
  end

  # what is called UTF-8 or ASCII and is not, is most often what Windows writes
  defp utf8(bytes), do: if(String.valid?(bytes), do: bytes, else: latin(bytes, @windows))

  defp latin(bytes, marks), do: for(<<c <- bytes>>, into: "", do: <<Map.get(marks, c, c)::utf8>>)

  defp utf16(<<0xFF, 0xFE, rest::binary>>, _), do: utf16(rest, "le")
  defp utf16(<<0xFE, 0xFF, rest::binary>>, _), do: utf16(rest, "be")

  defp utf16(bytes, order) do
    case :unicode.characters_to_binary(bytes, {:utf16, if(order == "le", do: :little, else: :big)}) do
      text when is_binary(text) -> text
      _ -> nil
    end
  end
end
