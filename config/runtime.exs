import Config

# the server, without the /v1 of its API; none, no `embed` step and no recall by likeness
embedder =
  case System.get_env("GRAPHBOARD_EMBEDDER_URL", "") do
    "" -> nil
    url -> url |> String.trim_trailing("/") |> String.replace_suffix("/v1", "")
  end

config :graphboard,
  database: System.get_env("GRAPHBOARD_DATABASE_URL"),
  embedder_url: embedder,
  embedder_model: System.get_env("GRAPHBOARD_EMBEDDER_MODEL", "qwen3-embedding-0.6b"),
  owner: System.get_env("GRAPHBOARD_OWNER", "owner"),
  port: String.to_integer(System.get_env("GRAPHBOARD_PORT", "8120")),
  bind: System.get_env("GRAPHBOARD_BIND", "127.0.0.1")
