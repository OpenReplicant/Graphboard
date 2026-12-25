defmodule Graphboard.Source do
  @moduledoc "Something that states its own things and links, which `Graphboard.Load` reads into the graph. What a source gives is `confirmed`."

  @doc "The board it goes to when no other is named."
  @callback board() :: String.t()

  @doc "What `Graphboard.Graph.add/3` takes, from the words that follow the source's name on the command line."
  @callback read(args :: [String.t()]) :: map

  @doc """
  For one that needs to know what is in the graph, such as its kinds: `ask` takes a path of the API and returns its answer. It is called
  instead of `read/1`.
  """
  @callback read_with(args :: [String.t()], ask :: (String.t() -> term)) :: map

  @doc """
  For one that can be watched (`Graphboard.Watch`): what is there now, cheaply, as a term that is another when something changed.
  """
  @callback look(args :: [String.t()]) :: term

  @doc "As `read/1`, with what it kept from the time before (nil at first), so that only what changed is read again: `{what, to keep}`."
  @callback read(args :: [String.t()], kept :: term) :: {map, term}

  @doc "One line that says what it reads, for the page of sources."
  @callback about() :: String.t()

  @doc "The words that follow its name on the command line, such as `\"DIR NAME\"`, for the page of sources."
  @callback args() :: String.t()

  @optional_callbacks look: 1, read: 2, read_with: 2, about: 0, args: 0
end
