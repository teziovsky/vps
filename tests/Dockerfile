ARG BASE=debian:trixie-slim
FROM ${BASE}
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
 && apt-get install -y --no-install-recommends bats shellcheck jq git sudo zsh ca-certificates openssh-client \
 && rm -rf /var/lib/apt/lists/* \
 && useradd -m -s /bin/bash tester
USER tester
WORKDIR /code
CMD ["bats", "/code/tests"]
