# Tools only: the checkout is mounted at run time. Multi-arch (amd64 + arm64).
# Gems install into the /usr/local/bundle volume before each Takt job
# (takt.yml prepare), so they outlive the job; test/takt_test.rb pins this.
ARG RUBY_VERSION=3.4
FROM ruby:${RUBY_VERSION}-slim

RUN apt-get update \
  && apt-get install -y --no-install-recommends build-essential git curl procps \
  && rm -rf /var/lib/apt/lists/*

ENV BUNDLE_PATH=/usr/local/bundle
ENV LANG=C.UTF-8
VOLUME ["/usr/local/bundle"]
