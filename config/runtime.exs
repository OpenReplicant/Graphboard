import Config

config :graphboard,
  database: System.get_env("GRAPHBOARD_DATABASE_URL"),
  owner: System.get_env("GRAPHBOARD_OWNER", "owner"),
  port: String.to_integer(System.get_env("GRAPHBOARD_PORT", "8120")),
  bind: System.get_env("GRAPHBOARD_BIND", "127.0.0.1")
