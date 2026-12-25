# What the images contain of others

Graphboard itself is Apache-2.0 (`LICENSE`). No image is published: they are built where they run, from what is pinned in `Containerfile`,
`db/Containerfile`, `connect/Containerfile` and `mix.lock`. Whoever passes an image on passes on what is in it, under its licence.

## The server (`Containerfile`)

The licence files that the Elixir packages bring are in the image under `/app/licenses`. db_connection and postgrex bring none: theirs is
Apache-2.0, whose text is `/app/licenses/LICENSE`.

| Part | Licence |
| --- | --- |
| Erlang/OTP and Elixir, in the release | Apache-2.0 |
| bandit, phoenix, phoenix_html, phoenix_live_view, phoenix_pubsub, phoenix_template, saxy, thousand_island, websock, websock_adapter, yaml_elixir | MIT |
| yamerl | BSD-2-Clause |
| db_connection, decimal, hpax, mime, plug, plug_crypto, postgrex, telemetry | Apache-2.0 |
| [force-graph](https://github.com/vasturiano/force-graph) 1.52.1, in `priv/static` | MIT (`force-graph.LICENSE` beside it) |
| [G6](https://github.com/antvis/G6) 5.1.1, in `priv/static` | MIT (`g6.LICENSE` beside it) |
| `priv/static/map.js`, as it is in [Cascode](https://github.com/OpenReplicant/Cascode) at edbd33e | Apache-2.0 |

The base is Alpine 3.22, with its packages under their own licences (`apk list -I` in the image says which). Among them musl (MIT), BusyBox
(GPL-2.0-only), OpenSSL (Apache-2.0), ncurses (X11), libstdc++ (GPL with the GCC runtime exception) and poppler-utils
(GPL-2.0-or-later), which reads PDF and is run as a program of its own.

## The database (`db/Containerfile`)

| Part | Licence |
| --- | --- |
| PostgreSQL 17 | PostgreSQL License |
| [pgvector](https://github.com/pgvector/pgvector) 1.0.0 | PostgreSQL License (`/usr/share/doc/pgvector`) |
| [pgGraph](https://github.com/evokoa/pggraph) 1.2.1 | Apache-2.0 (`/usr/share/doc/pggraph`, with its notice) |

The base is Debian bookworm; each package has its licence in `/usr/share/doc/PACKAGE/copyright`.

## The connector (`connect/Containerfile`)

[dlt](https://github.com/dlt-hub/dlt) (Apache-2.0) and what `connect/requirements.txt` pins, each under its own licence.
