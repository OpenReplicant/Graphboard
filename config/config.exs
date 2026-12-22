import Config

config :phoenix, :json_library, JSON
config :phoenix, :filter_parameters, ["text", "query", "password", "key"]
config :postgrex, :json_library, JSON
config :graphboard, Graphboard.Web.Endpoint, []
config :logger, level: if(config_env() == :test, do: :warning, else: :info)
