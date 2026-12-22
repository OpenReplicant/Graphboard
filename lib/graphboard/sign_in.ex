defmodule Graphboard.SignIn do
  @moduledoc """
  Signing in with a name and a key or password, and the sessions that come of it. The rules are functions in Postgres
  (`priv/sql/004_sign_in.sql`), so another program can use them the same way; this process tells the open pages when a session ends.

  A session is known by the hash of its token. Only the browser has the token.
  """
  use GenServer
  alias Graphboard.{Access, DB}

  @doc "`{:ok, token}`, or `{:error, why}`: `:wrong`, or `:wait` after too many failures in this name."
  def sign_in(name, secret, device \\ "") do
    if text?(name) and text?(secret) do
      case DB.system("select token, why from graphboard.sign_in($1, $2, $3)", [name, secret, printable(device)]) do
        [%{"why" => nil, "token" => token}] -> {:ok, token}
        [%{"why" => why}] -> {:error, why(why)}
      end
    else
      {:error, :wrong}
    end
  end

  @doc "The session with this hash, as its `id` and `principal`, or `nil` when there is none or it has ended."
  def signed_in(hash), do: "select id, principal from graphboard.signed_in($1)" |> DB.system([hash]) |> List.first()

  def sign_out(hash), do: DB.system("select graphboard.sign_out($1)", [hash]) && :ok

  @doc """
  A new password for whoever the session is of, who gives the key or password they have now; their other sessions end.
  `:ok`, or `{:error, why}`: as `sign_in/3`, `:length`, or `:signed_out`.
  """
  def set_password(hash, secret, new) do
    if text?(secret) and text?(new) do
      case DB.system("select graphboard.set_password($1, $2, $3) as why", [hash, secret, new]) do
        [%{"why" => nil}] -> :ok
        [%{"why" => why}] -> {:error, why(why)}
      end
    else
      {:error, :wrong}
    end
  end

  @doc "The caller gets `{Graphboard.SignIn, :ended}` when this session ends."
  def subscribe(id), do: Phoenix.PubSub.subscribe(Graphboard.PubSub, "session:" <> id)

  defdelegate hash(token), to: Access

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    {_, _} = Postgrex.Notifications.listen(DB.Notify, "graphboard_session")
    {:ok, nil}
  end

  @impl true
  def handle_info({:notification, _, _, _, id}, s) do
    Phoenix.PubSub.broadcast(Graphboard.PubSub, "session:" <> id, {__MODULE__, :ended})
    {:noreply, s}
  end

  defp why("wrong"), do: :wrong
  defp why("wait"), do: :wait
  defp why("length"), do: :length
  defp why("signed out"), do: :signed_out

  # Postgres has no text with a zero in it
  defp text?(t), do: is_binary(t) and String.valid?(t) and not String.contains?(t, <<0>>)
  defp printable(t), do: if(text?(t), do: t, else: "")
end
