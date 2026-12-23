import Config

# Only read when Graphboard runs alone; another program gives the same as options (`Graphboard`). The two secrets,
# GRAPHBOARD_DATABASE_URL and GRAPHBOARD_OWNER_KEY, are read where they are used.
config :graphboard, :alone,
  owner: System.get_env("GRAPHBOARD_OWNER", "owner"),
  port: String.to_integer(System.get_env("GRAPHBOARD_PORT", "8120")),
  bind: System.get_env("GRAPHBOARD_BIND", "127.0.0.1"),
  embedder_url: System.get_env("GRAPHBOARD_EMBEDDER_URL"),
  embedder_model: System.get_env("GRAPHBOARD_EMBEDDER_MODEL", "qwen3-embedding-0.6b"),
  embedder_wait: String.to_integer(System.get_env("GRAPHBOARD_EMBEDDER_WAIT", "5000")),
  passage_chars: String.to_integer(System.get_env("GRAPHBOARD_PASSAGE_CHARS", "1200")),
  time_zone: System.get_env("GRAPHBOARD_TIME_ZONE", "UTC")
