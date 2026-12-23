# The server and the page. The database is another container (db/Containerfile).
FROM docker.io/library/elixir:1.18.4-otp-27-alpine@sha256:dcb48d7210897f6453584f050147459417276359fa9c366dae0fbc212e5a862b AS build
WORKDIR /src
ENV MIX_ENV=prod
COPY mix.exs mix.lock ./
# before the dependencies: they are compiled with it (Postgrex's JSON library)
COPY config config
RUN mix local.hex --force && mix local.rebar --force && mix deps.get --only prod && mix deps.compile
COPY priv priv
COPY lib lib
RUN mix compile --warnings-as-errors && mix release

FROM docker.io/library/alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f
# poppler-utils: pdftotext and pdfinfo, for a folder of papers
RUN apk add --no-cache libstdc++ ncurses-libs openssl poppler-utils~=25.04 && adduser -D -u 1000 graphboard
COPY --from=build --chown=graphboard /src/_build/prod/rel/graphboard /app
USER graphboard
ENV GRAPHBOARD_BIND=0.0.0.0 LANG=C.UTF-8 RELEASE_DISTRIBUTION=none RELEASE_TMP=/tmp
EXPOSE 8120
CMD ["/app/bin/graphboard", "start"]
