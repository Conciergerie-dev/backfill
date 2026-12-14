# Both Debian stages require the eMudhra trust-store fix and DSA-6613-1.
ARG CA_CERTIFICATES_MIN_VERSION=20250419+deb13u1
ARG ZLIB_MIN_VERSION=1:1.3.dfsg+really1.3.1-1+deb13u1

# ---- Build Stage ----
FROM hexpm/elixir:1.20.5-erlang-28.5.0.8-debian-trixie-20261104-slim AS builder

ARG CA_CERTIFICATES_MIN_VERSION
ARG ZLIB_MIN_VERSION

RUN apt-get update -y && \
    apt-get install -y --no-install-recommends build-essential git curl ca-certificates zlib1g && \
    dpkg --compare-versions "$(dpkg-query -W -f='${Version}' ca-certificates)" ge "$CA_CERTIFICATES_MIN_VERSION" && \
    dpkg --compare-versions "$(dpkg-query -W -f='${Version}' zlib1g)" ge "${ZLIB_MIN_VERSION:?}" && \
    apt-get clean && rm -rf /var/lib/apt/lists/*

# Install Node.js LTS
ARG NODE_VERSION=24.22.3
RUN curl -fsSL https://deb.nodesource.com/setup_24.x | bash - && \
    apt-get install -y --no-install-recommends "nodejs=${NODE_VERSION}-1nodesource1" && \
    apt-get clean && rm -rf /var/lib/apt/lists/*

# Install pnpm
RUN corepack enable && corepack prepare pnpm@10.34.9 --activate

WORKDIR /app

RUN mix local.hex --force && mix local.rebar --force

ENV MIX_ENV=prod

# Cache dependency layer
COPY mix.exs mix.lock VERSION LICENSE NOTICE ./
ARG VERSION
RUN test -z "$VERSION" || test "$VERSION" = "$(cat /app/VERSION)"
COPY apps/backfill_core/mix.exs apps/backfill_core/mix.exs
COPY apps/backfill_app/mix.exs apps/backfill_app/mix.exs
COPY packages/connector-sdk packages/connector-sdk
COPY connectors/mercury connectors/mercury
COPY connectors/qonto connectors/qonto
COPY config/config.exs config/prod.exs config/

RUN mix deps.get --only prod && mix deps.compile --skip-local-deps

# Cache assets layer
COPY package.json pnpm-workspace.yaml pnpm-lock.yaml ./
COPY apps/backfill_app/assets/package.json apps/backfill_app/assets/
RUN pnpm install --frozen-lockfile --filter ./apps/backfill_app/assets...

# Compile application
COPY apps/backfill_core/priv apps/backfill_core/priv
COPY apps/backfill_core/lib apps/backfill_core/lib
COPY apps/backfill_app/priv apps/backfill_app/priv
COPY apps/backfill_app/lib apps/backfill_app/lib

RUN mix compile

# Build assets
COPY apps/backfill_app/assets apps/backfill_app/assets
RUN mix assets.deploy

# Copy runtime config (after compile — changes don't require recompile)
COPY config/runtime.exs config/

# Copy release overlays
COPY rel rel
COPY licenses licenses
COPY scripts/collect_licenses.mjs scripts/collect_licenses.mjs

# Backfill ships as one release containing the core and web applications.
RUN mix release backfill

# ---- Runner Stage ----
FROM debian:trixie-20261104-slim

ARG CA_CERTIFICATES_MIN_VERSION
ARG ZLIB_MIN_VERSION

RUN apt-get update -y && \
    apt-get install -y --no-install-recommends \
      age curl libstdc++6 openssl libncurses6 locales ca-certificates zlib1g && \
    dpkg --compare-versions "$(dpkg-query -W -f='${Version}' ca-certificates)" ge "$CA_CERTIFICATES_MIN_VERSION" && \
    dpkg --compare-versions "$(dpkg-query -W -f='${Version}' zlib1g)" ge "${ZLIB_MIN_VERSION:?}" && \
    apt-get clean && rm -rf /var/lib/apt/lists/*

# Set locale
RUN sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen && locale-gen
ENV LANG=en_US.UTF-8 \
    LANGUAGE=en_US:en \
    LC_ALL=en_US.UTF-8

WORKDIR /app
RUN mkdir -p /data/storage /data/exports && chown -R nobody:nogroup /app /data

ENV RELEASE_NAME=backfill
COPY --from=builder --chown=nobody:root /app/_build/prod/rel/backfill ./
COPY --from=builder --chown=nobody:root /app/VERSION ./VERSION

ARG VERSION=development
ARG GIT_REVISION=unknown
LABEL org.opencontainers.image.version=$VERSION \
      org.opencontainers.image.revision=$GIT_REVISION \
      org.opencontainers.image.source="https://github.com/backfill-io/backfill"

USER nobody

CMD ["/app/bin/server"]
