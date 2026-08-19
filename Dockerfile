# adnanh/webhook, packaged from the pinned upstream release binary.
#
# Why not a prebuilt image: upstream publishes no official container image
# (no Dockerfile in the repo, ghcr.io/adnanh/webhook does not exist). The
# alternatives are third-party publishers -- almir/webhook, thecatlady/webhook.
# Depending on one of those puts a link in the deploy chain that nobody here
# controls, which is precisely how the Watchtower situation happened. Upstream
# does ship signed multi-arch release binaries, so we consume those directly and
# pin them by digest.
#
# Bumping the version: change WEBHOOK_VERSION, then recompute both sums:
#   for a in amd64 arm64; do
#     curl -sSL https://github.com/adnanh/webhook/releases/download/$V/webhook-linux-$a.tar.gz \
#       | sha256sum
#   done
FROM debian:12-slim AS fetch

ARG WEBHOOK_VERSION=2.8.3
ARG SHA256_AMD64=3cdf93f0615f11bfc575c158d0d613666394228f6e830ff6f792178933773f7b
ARG SHA256_ARM64=960187f361ca49403e0d3fce546c0a1999095a4ee6934a57ab8fef3170f2ddc8
ARG TARGETARCH

RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends ca-certificates curl; \
    rm -rf /var/lib/apt/lists/*; \
    # TARGETARCH is only populated by BuildKit. Plain `docker build` and
    # `podman build` without --platform leave it empty, so fall back to the
    # build host's own architecture rather than failing.
    arch="${TARGETARCH:-$(dpkg --print-architecture)}"; \
    case "${arch}" in \
      amd64) sum="${SHA256_AMD64}" ;; \
      arm64) sum="${SHA256_ARM64}" ;; \
      *) echo "unsupported architecture: ${arch}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL -o /tmp/webhook.tar.gz \
      "https://github.com/adnanh/webhook/releases/download/${WEBHOOK_VERSION}/webhook-linux-${arch}.tar.gz"; \
    echo "${sum}  /tmp/webhook.tar.gz" | sha256sum -c -; \
    tar -xzf /tmp/webhook.tar.gz -C /tmp; \
    install -m 0755 "/tmp/webhook-linux-${arch}/webhook" /usr/local/bin/webhook; \
    /usr/local/bin/webhook -version

FROM debian:12-slim

# ca-certificates only: the listener itself makes no outbound calls, but a
# project's deploy script commonly does (registry pull, health check, Slack).
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends ca-certificates; \
    rm -rf /var/lib/apt/lists/*; \
    useradd --system --create-home --shell /usr/sbin/nologin webhook

COPY --from=fetch /usr/local/bin/webhook /usr/local/bin/webhook

# Config and scripts are mounted by the adopting project, never baked in --
# keeping this image generic is the whole point. See hooks/README.md.
VOLUME ["/config"]
EXPOSE 9000

# Runs as an unprivileged user by default. A project whose deploy script needs
# the host container runtime must grant that explicitly (see hooks/README.md,
# "Reaching the container runtime") -- it is deliberately not granted here.
USER webhook

ENTRYPOINT ["/usr/local/bin/webhook"]
CMD ["-hooks", "/config/hooks.json", \
     "-ip", "0.0.0.0", \
     "-port", "9000", \
     "-http-methods", "POST", \
     "-verbose"]
