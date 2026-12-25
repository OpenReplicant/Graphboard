defmodule Graphboard.MixProject do
  use Mix.Project

  # Elixir 1.18.4 on OTP 27.3.4, as Cascode and Morphogen
  def project do
    [
      app: :graphboard,
      version: "0.1.0",
      description:
        "A graph on Postgres that programs and people write to and read from at once, with a live page and MCP",
      source_url: "https://github.com/OpenReplicant/Graphboard",
      package: [licenses: ["Apache-2.0"], links: %{"GitHub" => "https://github.com/OpenReplicant/Graphboard"}],
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      # a release is taken when it is a week old, by when most that were tampered with have been found; HEX_COOLDOWN=0d (or 3d, 2w) sets another wait
      hex: [cooldown: "7d"],
      deps: [
        {:postgrex, "0.23.1"},
        {:phoenix, "1.8.19"},
        {:phoenix_live_view, "1.2.18"},
        {:phoenix_html, "4.4.0"},
        {:bandit, "1.16.0"},
        {:saxy, "1.7.1"},
        # reads the YAML of catalogs and API descriptions (MIT; yamerl, which it uses, BSD-2-Clause)
        {:yaml_elixir, "2.13.1"},
        {:lazy_html, "0.1.17", only: :test}
      ]
    ]
  end

  def application, do: [extra_applications: [:logger, :crypto, :inets, :ssl, :xmerl], mod: {Graphboard.Application, []}]
end
