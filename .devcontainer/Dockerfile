# Tools only: the checkout is mounted at run time. Multi-arch (amd64 + arm64).
ARG RUBY_VERSION=3.4
FROM ruby:${RUBY_VERSION}-slim

RUN apt-get update \
  && apt-get install -y --no-install-recommends build-essential git curl procps \
  && rm -rf /var/lib/apt/lists/*

ENV BUNDLE_PATH=/usr/local/bundle
