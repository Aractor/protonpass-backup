FROM golang:1.26-alpine AS scheduler

RUN CGO_ENABLED=0 GOBIN=/out go install -trimpath -ldflags="-s -w" \
    github.com/aptible/supercronic@v0.2.45

FROM debian:trixie-slim AS proton-cli

ARG TARGETARCH
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl \
    && rm -rf /var/lib/apt/lists/*

RUN set -eu; \
    case "$TARGETARCH" in \
      amd64) arch=x86_64; hash=c23dd5acb5acbc66a6a19741c2e3f36080e949c2e753e23ecf4ced95b8cbe555 ;; \
      arm64) arch=aarch64; hash=ea1b91740b65e153b5bda44b1b30fab7a8a98af8be24c290cb2fcd688918e1b1 ;; \
      *) echo "Unsupported architecture: $TARGETARCH" >&2; exit 1 ;; \
    esac; \
    curl --fail --silent --show-error --location \
      "https://proton.me/download/pass-cli/2.8.2/pass-cli-linux-$arch" \
      --output /usr/local/bin/pass-cli; \
    printf '%s  %s\n' "$hash" /usr/local/bin/pass-cli | sha256sum --check --strict; \
    chmod 755 /usr/local/bin/pass-cli

FROM debian:trixie-slim

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        ca-certificates libssl3t64 python3 python3-pyzipper tzdata util-linux \
    && rm -rf /var/lib/apt/lists/*

COPY --from=proton-cli /usr/local/bin/pass-cli /usr/local/bin/pass-cli
COPY --from=scheduler /out/supercronic /usr/local/bin/supercronic
COPY --chmod=755 docker-entrypoint.sh proton-pass-backup.sh /usr/local/bin/
COPY package-vaults.py export-progress.py token-expiration.py /usr/local/bin/

ENV HOME=/tmp \
    PROTON_PASS_DISABLE_TELEMETRY=1 \
    BACKUP_SCHEDULE="15 3 * * *" \
    TZ=Etc/UTC

USER 1000:1000
RUN pass-cli export archive --help >/dev/null
USER root

ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]
CMD ["schedule"]
