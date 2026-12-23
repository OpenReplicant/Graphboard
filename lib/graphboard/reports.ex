defmodule Graphboard.Reports do
  @moduledoc """
  What a crash leaves in the log: the kind of error and where it was, never the values. A stack trace shows what a function was called
  with, and an error often what it choked on: a request with its key, what somebody wrote, a password that was being typed.
  """

  @doc "From now on: `:all` crashes, or, in the node of another program, only those (`:own`) that Graphboard's code had a part in."
  def start(which) do
    filters = List.keydelete(:logger.get_primary_config().filters, __MODULE__, 0)
    # last, so after Elixir's own, which puts the reason of every crash in the metadata
    :logger.set_primary_config(:filters, filters ++ [{__MODULE__, {&__MODULE__.without_values/2, which}}])
  end

  @doc false
  def without_values(%{meta: %{crash_reason: {_, stack}}} = event, which) when is_list(stack),
    do: if(which == :all or Enum.any?(stack, &own?/1), do: cut(event), else: event)

  def without_values(event, _), do: event

  defp own?(at), do: is_tuple(at) and String.starts_with?(inspect(elem(at, 0)), "Graphboard")

  defp cut(%{meta: %{crash_reason: {why, stack}} = meta} = event) do
    text = ["crashed: ", kind(why), Enum.map(stack, &["\n    ", place(&1)])]
    meta = meta |> Map.drop([:conn]) |> Map.put(:crash_reason, {kind(why), []})
    %{event | msg: {:string, text}, meta: meta}
  end

  # these say what Postgres refused or that it is away, in words of their own
  defp kind(%Postgrex.Error{postgres: %{code: code}}), do: "Postgrex.Error #{code}"

  defp kind(%DBConnection.ConnectionError{} = e),
    do: "DBConnection.ConnectionError " <> hd(String.split(e.message, "\n"))

  defp kind(%{__exception__: true, __struct__: name}), do: inspect(name)
  defp kind({:nocatch, _}), do: "a throw"
  defp kind(why) when is_atom(why), do: inspect(why)
  defp kind(why) when is_tuple(why) and tuple_size(why) > 0 and is_atom(elem(why, 0)), do: inspect(elem(why, 0))
  defp kind(_), do: "an exit"

  defp place({module, name, args, at}) do
    arity = if is_list(args), do: length(args), else: args
    where = if at[:file], do: "#{at[:file]}:#{at[:line]}: ", else: ""
    [where, Exception.format_mfa(module, name, arity)]
  end

  defp place(_), do: "a function"
end
