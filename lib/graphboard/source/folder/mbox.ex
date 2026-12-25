defmodule Graphboard.Source.Folder.Mbox do
  @moduledoc """
  A mailbox file (mbox, RFC 4155): mails one after another, each beginning with a line `From ...`. Each is read as a saved mail is
  (`Graphboard.Source.Folder.Mail`). A line that begins one has an empty line above it and a header below it, so that a text in which
  somebody began a line with "From " stays one mail. Lines that the program quoted with `>` lose one of them (the form called mboxrd).
  At most 5,000 mails, and no more than 30 MB of text in all.
  """
  alias Graphboard.Source.Folder.Mail

  @mails 5_000
  @most_text 30_000_000

  @doc "`{:mbox, [{:mail, mail} | {:error, why}], left}` or `{:error, why}`."
  def read(bytes) do
    bytes = :binary.replace(bytes, "\r\n", "\n", [:global])

    if begins?(bytes) do
      starts =
        for {at, _} <- :binary.matches(bytes, "\n\nFrom "),
            begins?(binary_part(bytes, at + 2, min(byte_size(bytes) - at - 2, 2_000))),
            do: at + 2

      {starts, more} = Enum.split([0 | starts], @mails)
      ends = tl(starts) ++ [List.first(more, byte_size(bytes))]

      {mails, _, over} =
        Enum.zip(starts, ends)
        |> Enum.reduce({[], 0, 0}, fn {from, to}, {mails, size, over} ->
          if size > @most_text do
            {mails, size, over + 1}
          else
            mail = bytes |> binary_part(from, to - from) |> unquoted() |> Mail.read()

            {[mail | mails], size + text_size(mail), over}
          end
        end)

      left =
        if(more != [], do: ["only the first #{@mails} of #{@mails + length(more)} mails are read"], else: []) ++
          if(over > 0,
            do: [
              "there are more than #{div(@most_text, 1_000_000)} MB of text in it: #{over + length(more)} mails are not read"
            ],
            else: []
          )

      {:mbox, Enum.reverse(mails), left}
    else
      {:error, "it is broken, or not a mailbox: it does not begin with a line From and a header"}
    end
  end

  defp text_size({:mail, %{text: text}}), do: byte_size(text)
  defp text_size(_), do: 0

  # a "From " line, and a header after it
  defp begins?("From " <> rest) do
    case :binary.split(rest, "\n") do
      [_, next] -> Regex.match?(~r/\A>?[!-9;-~]{1,80}[ \t]?:/, next)
      _ -> false
    end
  end

  defp begins?(_), do: false

  defp unquoted(mail), do: Regex.replace(~r/^>(>*From )/m, mail, "\\1")
end
