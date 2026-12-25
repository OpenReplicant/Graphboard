# The server and the page. The database is another container (db/Containerfile).
FROM docker.io/library/elixir:1.18.4-otp-27-alpine@sha256:dcb48d7210897f6453584f050147459417276359fa9c366dae0fbc212e5a862b AS build
WORKDIR /src
ENV MIX_ENV=prod
COPY mix.exs mix.lock ./
COPY config config
RUN mix local.hex --force && mix local.rebar --force && mix deps.get --only prod && mix deps.compile
COPY priv priv
COPY lib lib
RUN mix compile --warnings-as-errors && mix release
# what the release holds of others, with their licences (NOTICES.md)
RUN for d in deps/*/; do for f in "$d"LICENSE* "$d"NOTICE*; do if [ -f "$f" ]; then install -D -m644 "$f" "/licenses/${f#deps/}"; fi; done; done
COPY LICENSE NOTICES.md /licenses/

FROM docker.io/library/alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f
# poppler-utils: pdftotext and pdfinfo, for a folder of papers
RUN apk add --no-cache libstdc++ ncurses-libs openssl poppler-utils~=25.04 && adduser -D -u 1000 graphboard
COPY --from=build --chown=graphboard /src/_build/prod/rel/graphboard /app
COPY --from=build /licenses /app/licenses
USER graphboard
ENV GRAPHBOARD_BIND=0.0.0.0 LANG=C.UTF-8 RELEASE_DISTRIBUTION=none RELEASE_TMP=/tmp
EXPOSE 8120
CMD ["/app/bin/graphboard", "start"]
