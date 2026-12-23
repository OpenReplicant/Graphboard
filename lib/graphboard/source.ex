defmodule Graphboard.Source do
  @moduledoc "Something that states its own things and links, which `Graphboard.Load` reads into the graph. What a source gives is `confirmed`."

  @doc "The board it goes to when no other is named."
  @callback board() :: String.t()

  @doc "What `Graphboard.Graph.add/3` takes, from the words that follow the source's name on the command line."
  @callback read(args :: [String.t()]) :: map
end
