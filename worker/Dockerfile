# The worker image for one project: everything an agent needs to work on a Rails app, and nothing
# that belongs to whoever runs the harness. Built and run on the worker machine, once for each
# project, at that project's Ruby version and with any system libraries it needs (worker/build-image).
#
# What is deliberately NOT in here: the repo (each run gets a fresh clone copied in), any git or
# GitHub credential, any app secret, and the Anthropic API key (a worker never holds it).

# The same base a Rails app's own Dockerfile uses, at the project's Ruby version.
ARG RUBY_VERSION
FROM ruby:${RUBY_VERSION}-slim

# Build tools and libraries the app's gems compile against, git for diffs, and the Postgres client.
# The database itself runs in a separate postgres:18 container, as it does in CI.
RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y \
      build-essential git curl ca-certificates pkg-config \
      libpq-dev libyaml-dev postgresql-client && \
    rm -rf /var/lib/apt/lists/*

# System libraries this one project's gems need and the list above lacks, named when the image
# is built (worker/build-image). Kept in the image's environment, so what an image was built
# with can be read back from it.
ARG PACKAGES=""
RUN [ -z "$PACKAGES" ] || (apt-get update -qq && \
    apt-get install --no-install-recommends -y $PACKAGES && \
    rm -rf /var/lib/apt/lists/*)
ENV HARNESS_PACKAGES="${PACKAGES}"

# An unprivileged user. Nothing the agent runs is root, and Claude Code refuses to skip
# permission checks as root.
RUN useradd --create-home --shell /bin/bash worker
USER worker
WORKDIR /home/worker

# Claude Code, installed for the worker user.
RUN curl -fsSL https://claude.ai/install.sh | bash
ENV PATH="/home/worker/.local/bin:${PATH}"

# bundler-audit, installed apart from any app's bundle, so a lockfile can be checked for known
# advisories without installing the app's gems first.
RUN gem install bundler-audit --no-document

# Gems install into the worker's home, not the system Ruby.
ENV BUNDLE_PATH="/home/worker/bundle" \
    RAILS_ENV=test \
    CI=true

# Each run's clone is copied to /home/worker/repo.
WORKDIR /home/worker/repo
CMD ["bash"]
