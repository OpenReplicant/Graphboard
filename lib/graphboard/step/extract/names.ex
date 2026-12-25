defmodule Graphboard.Step.Extract.Names do
  @moduledoc """
  Names in a text that nobody has told the graph of, without a model: what is written as a name is written. Five signs, each of which says little of
  other languages than English:

  - words with a capital one after the other, in the middle of a sentence or at least two of them (`Marshall Space Flight Center`);
  - a long form with its abbreviation, either way round (`Inertial Upper Stage (IUS)`), found as Schwartz and Hearst do (2003);
  - what is numbered (`S-340`, `Cascode#44`), and the path of a file (`web/login.ex`);
  - addresses of the web and of mail, the latter with the name before it (`Ann Bell <ann@bell.example>`);
  - words with a capital inside (`PostgREST`).

  Precision comes before finding all, so what is only perhaps a name is marked so: a model may be asked about it, and alone it is not added.
  """

  @most 100
  # what a line has at least that was cut by a program that writes lines of one length, so that a name may go on in the next
  @wrapped 50

  # words that begin a sentence, a mail or a line with a capital, and are no name nor the first word of one
  @plain ~w(
    a an the this that these those there here it its he she they we you i my our your his her their who whom whose what which when where why how
    in on at by to of for from with without within into onto upon over under above below after before during since until till while between among against
    across along around about through toward towards near beside besides beyond behind despite
    and or but nor so yet if then than as because although though unless whether whereas however therefore thus hence moreover also too only even just
    no not none nothing nobody neither either both each every all any some many most much more less few several other others another such same
    one two three four five six seven eight nine ten first second third last next new old
    is are was were be been being am do does did done has have had having will would can could shall should may might must
    let see note please thanks thank dear hi hello hey hallo good morning afternoon evening kind best warm regards cheers yours sincerely faithfully love lovely
    sorry yes ok okay well now soon later today tomorrow yesterday tonight once again still already never always often sometimes usually perhaps maybe
    subject from sent date cc bcc re fwd fw ps attachment attachments
    sir madam mr mrs ms miss dr prof team
    monday tuesday wednesday thursday friday saturday sunday january february march april june july august september october november december
    jan feb mar apr jun jul aug sep sept oct nov dec am pm est pst utc gmt
    figure table page chapter section part appendix ibid step steps example report reports agenda minutes
    on-call approximately according given based using following including instead otherwise finally additionally nonetheless testifying analysis nevertheless meanwhile
    old everything everybody everyone something somebody someone anything anybody reviewed
  )
  # and those that stand before a name
  @titles ~w(mr mrs ms miss dr prof sir madam dear)
  # a run that ends in one of these is what somebody does, not who
  @jobs ~w(manager director engineer president officer administrator chairman chairwoman chair secretary head chief professor supervisor assistant
    minister editor leader coordinator consultant owner operator member engineers managers directors officers officials)
  # what is written like a number of something, and is a standard, a format or a size
  @formats ~w(utf sha iso rfc mp gpt cve ipv http ps usb md aes rsa tls ssl covid)

  @doc """
  What `text` seems to name, each once, as `%{"name", "labels", "sure"}`: `labels` are other words for it that the text gives, and `sure` is
  false for what is only perhaps a name. `"form"` is there for what is written so that it can be nothing else: a number, a path, an address.
  """
  def in_text(text) do
    lines = lines(text)
    tokens = Enum.map(lines, &tokens/1)
    # words that are written small somewhere in the text are not names because they once begin a sentence
    small = for line <- tokens, {w, _} <- line, w == String.downcase(w), into: MapSet.new(), do: w
    {short, long} = lines |> Enum.flat_map(&defined/1) |> Enum.unzip()
    short = Map.new(Enum.zip(short, long))
    mails = Enum.flat_map(lines, &mails/1)

    runs = Enum.flat_map(tokens, &if(titled?(&1), do: [], else: runs(&1, small)))
    # said in the middle of a sentence, it is as sure where it begins one
    sure = for {name, true} <- runs, into: MapSet.new(), do: name

    (for({short, long} <- short, do: thing(long, [short], true)) ++
       mails ++
       Enum.flat_map(lines, &written/1) ++
       for({name, _} <- runs, not is_map_key(short, name), do: thing(name, [], name in sure)))
    |> Enum.filter(&(String.length(&1["name"]) in 3..@most))
    |> Enum.sort_by(&{not &1["sure"], &1["labels"] == []})
    |> Enum.uniq_by(&key(&1["name"]))
    |> with_mail()
    |> without_short_forms()
  end

  defp thing(name, labels, sure), do: %{"name" => name, "labels" => labels, "sure" => sure}

  @doc "By what a name is the same as another: its letters and digits, small, whatever stands between them."
  def key(name), do: name |> String.downcase() |> String.replace(~r/[\s\p{Z}]+/u, " ") |> String.trim()

  @doc "Whether `short` is some of the words of `long`, one after the other: `Lovingood` of `Judson Lovingood`."
  def short_for?(short, long) do
    {short, long} = {key(short), key(long)}
    short != long and String.contains?(" " <> long <> " ", " " <> short <> " ")
  end

  # who is once called by the whole name is that one where the text says less
  defp without_short_forms(things) do
    words = fn t -> [t["name"] | t["labels"]] end

    Enum.reject(things, fn t ->
      Enum.any?(things, fn o ->
        o != t and Enum.any?(words.(o), &(key(&1) == key(t["name"]) or short_for?(t["name"], &1)))
      end)
    end)
  end

  # `farid@bell.example` is the address of the Farid Haddad of the same text
  defp with_mail(things) do
    {mails, others} = Enum.split_with(things, &(&1["name"] =~ ~r/\A\S+@\S+\z/))

    Enum.reduce(mails, others, fn mail, others ->
      words =
        mail["name"]
        |> String.downcase()
        |> String.split("@")
        |> hd()
        |> String.split(~r/[._+-]/)
        |> Enum.filter(&(String.length(&1) >= 3))

      whose = fn t ->
        t["name"] =~ ~r/\A\p{Lu}[^\d\/:#]* \p{Lu}/u and Enum.any?(String.split(key(t["name"])), &(&1 in words))
      end

      case Enum.find_index(others, whose) do
        nil -> [mail | others]
        i -> List.update_at(others, i, &%{&1 | "labels" => Enum.uniq(&1["labels"] ++ [mail["name"]])})
      end
    end)
  end

  defp lines(text) do
    text
    |> String.replace(~r/[*`]{1,3}(?=\S)|(?<=\S)[*`]{1,3}/, "")
    |> String.split("\n")
    |> Enum.chunk_while(
      nil,
      fn
        line, nil -> {:cont, line}
        line, before -> if go_on?(before, line), do: {:cont, before <> "\n" <> line}, else: {:cont, before, line}
      end,
      &{:cont, &1, nil}
    )
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.map(&String.replace(&1, "\n", " "))
  end

  defp go_on?(before, line) do
    last = before |> String.split("\n") |> List.last()

    String.length(last) >= @wrapped and not String.ends_with?(last, ~w(. : ! ?)) and String.trim(line) != "" and
      not String.starts_with?(line, ["#", "-", "|", ">"])
  end

  ## Written so that it can only be a name

  defp written(line) do
    ids =
      for [id, letters] <- Regex.scan(~r/(?<![\p{L}\p{N}\/#_-])(\p{Lu}{1,6})-\d{1,7}(?![\p{L}\p{N}]|[-.\/]\d)/u, line),
          String.downcase(letters) not in @formats,
          do: id

    numbered = Regex.scan(~r/(?<![\p{L}\p{N}\/])[\p{L}][\p{L}\p{N}_.-]*#\d+(?![\p{L}\p{N}])/u, line)

    files =
      Regex.scan(
        ~r/(?<![\p{L}\p{N}\/:.@-])[\p{L}\p{N}_-]+(?:\/[\p{L}\p{N}_.-]+)*\/[\p{L}\p{N}_-]+\.[a-z]{1,5}\b(?!\/)/u,
        line
      )

    pages = Regex.scan(~r/https?:\/\/[^\s<>"')\]]*[\p{L}\p{N}\/]/u, line)

    for [name | _] <- Enum.map(ids, &[&1]) ++ numbered ++ files ++ pages,
        do: name |> thing([], true) |> Map.put("form", true)
  end

  # an address, and who has it where the name is written before it
  defp mails(line) do
    for [_, name, mail] <-
          Regex.scan(
            ~r/(?:"?([^"<>:;,@]{0,80}?)"?\s*<)?([\p{L}\p{N}._%+-]+@[\p{L}\p{N}-]+(?:\.[\p{L}\p{N}-]+)+)>?/u,
            line
          ) do
      name = String.trim(name)

      if name =~ ~r/\A\p{Lu}[\p{L}.'’-]*( \p{L}[\p{L}.'’-]*){1,4}\z/u,
        do: thing(name, [mail], true),
        else: thing(mail, [], true)
    end
  end

  # `Long Form (LF)`, `LF (Long Form)`: the letters of the short one are found in the long one from the end, the first at the beginning of a word
  defp defined(line) do
    for [_, before, inside] <- Regex.scan(~r/([^()\[\]]*?)\s?[(\[]([^()\[\]]{2,80})[)\]]/u, line),
        {short, long} <- [pair(before, inside)],
        short != nil,
        do: {short, long}
  end

  defp pair(before, inside) do
    last = before |> String.split() |> List.last("")

    with true <- short?(inside), form when form != nil <- long(inside, before) do
      {inside, form}
    else
      _ -> if short?(last) and long(last, inside) == inside, do: {last, inside}, else: {nil, nil}
    end
  end

  defp short?(word), do: word =~ ~r/\A\p{Lu}[\p{L}\p{N}&-]{1,9}\z/u and length(Regex.scan(~r/\p{Lu}/u, word)) >= 2

  defp long(short, before) do
    most = min(String.length(short) + 5, String.length(short) * 2)
    words = before |> String.split(~r/[\s]+/, trim: true) |> Enum.take(-most)
    letters = short |> String.downcase() |> String.graphemes() |> Enum.filter(&(&1 =~ ~r/[\p{L}\p{N}]/u))

    # the fewest words that have the letters in their order
    Enum.find_value(1..length(words)//1, fn n ->
      [first | _] = some = Enum.take(words, -n)

      if String.starts_with?(String.downcase(first), hd(letters)) and first =~ ~r/\A\p{Lu}/u and
           n >= min(2, length(letters)) and
           in_order?(letters, some |> Enum.join(" ") |> String.downcase() |> String.graphemes()) and
           begins(letters, some),
         do: Enum.join(some, " ")
    end)
  end

  defp in_order?([], _), do: true
  defp in_order?(_, []), do: false
  defp in_order?([l | letters], [l | text]), do: in_order?(letters, text)
  defp in_order?(letters, [_ | text]), do: in_order?(letters, text)

  # most of the letters begin a word: `KSC` is not `Kiosk`
  defp begins(letters, words) do
    first = for w <- words, part <- String.split(w, "-", trim: true), do: part |> String.first() |> String.downcase()
    Enum.count(letters, &(&1 in first)) * 3 >= length(letters) * 2
  end

  ## Words with a capital, one after the other

  # each word with what stands before it: `:start` of a sentence, `:cut` (a mark, so that no name goes on over it) or `:word`
  defp tokens(line) do
    ~r/https?:\/\/\S+|\S+@\S+|\d{1,3}(?:,\d{3})+|[\p{L}\p{N}](?:[\p{L}\p{N}_\-#\/.'’]*[\p{L}\p{N}])?\.?|[^\s]/u
    |> Regex.scan(line)
    |> Enum.map_reduce(:start, fn [t], place ->
      cond do
        t =~ ~r/\A[.!?]\z/ ->
          {nil, :start}

        t =~ ~r/\A["“”'‘’(\[]\z/u ->
          {nil, if(place == :start, do: :start, else: :cut)}

        t =~ ~r/\A:\z/ ->
          {nil, :start}

        t == "&" ->
          {{"&", place}, :word}

        not (t =~ ~r/\A[\p{L}\p{N}]/u) ->
          {nil, if(place == :start, do: :start, else: :cut)}

        t =~ ~r/@|:\/\// ->
          {nil, :cut}

        # an initial or a title goes on, any other full stop ends the sentence
        String.ends_with?(t, ".") and
            (t =~ ~r/\A(\p{Lu}\.)+\z/u or String.downcase(String.trim_trailing(t, ".")) in @titles) ->
          {{t, place}, :word}

        String.ends_with?(t, ".") ->
          {{String.trim_trailing(t, "."), place}, :start}

        t =~ ~r/['’]s\z/u ->
          {{String.replace(t, ~r/['’]s\z/u, ""), place}, :cut}

        true ->
          {{t, place}, :word}
      end
    end)
    |> elem(0)
    |> Enum.reject(&is_nil/1)
  end

  # a heading where every word has a capital: also those that no name has one for in its middle
  defp titled?(tokens),
    do:
      Enum.any?(tokens, fn {w, place} -> place == :word and w in ~w(The A An And Or In On At By For From With To Up) end)

  defp runs(tokens, small) do
    runs = capitals(tokens)
    # one capital in the middle of a sentence tells nothing in a language that writes every noun so
    alone = for {[{w, place}], _} <- runs, place != :start, uniq: true, do: w
    nouns? = length(alone) >= 4 and length(alone) * 6 > length(tokens)

    runs
    |> Enum.map_reduce(false, fn {run, before}, job? ->
      # what comes after `Director of` or `Manager for` is most often the rest of what they do
      rest? = job? and before != [] and Enum.all?(before, &(&1 in ~w(of for and the)))

      named =
        for {name, sure} <- name(run, before, small), do: {name, sure and not rest? and not (nouns? and few?(run))}

      {named, rest? or job?(run)}
    end)
    |> elem(0)
    |> Enum.concat()
  end

  # the words with a capital that follow each other, each such run with the small words between it and the one before, in the same sentence
  defp capitals(tokens) do
    {runs, run, before} =
      Enum.reduce(tokens, {[], [], []}, fn {w, place} = t, {runs, run, before} ->
        cond do
          run != [] and place == :word and (capital?(w) or number?(w) or w in ["of", "&"]) -> {runs, [t | run], before}
          capital?(w) -> {ended(runs, run, before), [t], if(place == :start or run != [], do: [], else: before)}
          true -> {ended(runs, run, before), [], if(place == :start or run != [], do: [w], else: before ++ [w])}
        end
      end)

    runs |> ended(run, before) |> Enum.reverse()
  end

  defp ended(runs, [], _), do: runs
  defp ended(runs, run, before), do: [{Enum.reverse(run), before} | runs]

  defp capital?(w), do: w =~ ~r/\A\p{Lu}/u or w =~ ~r/\A\p{Ll}+\p{Lu}/u
  defp number?(w), do: w =~ ~r/\A(\d{1,4}\p{Lu}?|[IVX]+)\z/u
  defp shout?(w), do: w == String.upcase(w) and w =~ ~r/\p{Lu}{2}/u

  defp plain?(w) do
    w = w |> String.downcase() |> String.trim_trailing(".")
    w in @plain or String.trim_trailing(w, "s") in @plain or w =~ ~r/\A(i['’]|\d+\z)/u
  end

  defp job?(run) do
    # `Deputy Director of Science` is one, and `Director Ann Bell` is somebody
    run
    |> Enum.map(&elem(&1, 0))
    |> Enum.take_while(&(&1 != "of"))
    |> List.last()
    |> String.downcase()
    |> Kernel.in(@jobs)
  end

  defp few?([_]), do: true
  defp few?([{_, place}, _]), do: place == :start
  defp few?(_), do: false

  defp name(run, before, small) do
    # what stands before the name, and what is left over after it
    {plain, cut} = Enum.split_while(run, fn {w, _} -> plain?(w) end)
    before = List.last(before ++ for({w, _} <- plain, do: String.downcase(w)))

    cut =
      cut
      |> Enum.reverse()
      |> Enum.drop_while(fn {w, _} -> w in ["of", "&"] or (plain?(w) and not number?(w)) end)
      |> Enum.reverse()

    words = Enum.map(cut, &elem(&1, 0))

    cond do
      cut == [] or job?(cut) or Enum.any?(words, &String.contains?(&1, "#")) -> []
      match?([_], cut) -> one(hd(cut), before, small)
      # `Lease of 3`, `James A.`, or words that shout
      number?(List.last(words)) and Enum.at(words, -2) == "of" -> []
      String.ends_with?(List.last(words), ".") or Enum.count(words, &shout?/1) > 2 -> []
      # `Use GET`
      match?([{_, :start}, _], cut) and shout?(List.last(words)) -> [{List.last(words), false}]
      true -> [{Enum.join(words, " "), true}]
    end
  end

  defp one({w, place}, before, small) do
    cond do
      # a capital inside
      w =~ ~r/\p{Ll}\p{Lu}/u and w =~ ~r/\A[\p{L}\p{N}]+\z/u ->
        [{w, true}]

      # `O-ring`; what is numbered is found by itself
      w =~ ~r/[#\/]|-\d|\A\p{Lu}-\p{Ll}/u ->
        []

      String.length(w) < 3 or String.downcase(w) in small ->
        []

      shout?(w) ->
        [{w, false}]

      # `the Contractor`, `all Materials`
      before in ~w(the a an this that these those all any each every such said no our your his her their its my) ->
        [{w, false}]

      true ->
        [{w, place != :start}]
    end
  end
end
