# custom-cd

**Retired.** This repo duplicated an existing, more complete implementation
of the same webhook-listener mandate — `webhook_listener` in
[`BU-Spark/spark-ansible`](https://github.com/BU-Spark/spark-ansible),
which was built first but not discoverable from here. See ADR-0004
(`spark-herbaria-dev/docs/decisions/0004-*`) / ADR-0010 (`data-at-spark`,
paired) for the full reasoning. Use `webhook_listener` for any new adopting
project; nothing further will land here.

---

A shared webhook deploy listener for Spark projects.

A registry or repository pushes an event. This listener verifies it and runs
**your** script. That's the whole tool.

It does not know what "deploy" means. It does not pull images, restart
containers, or run migrations — your script does. That separation is the point:
the listener is identical across projects, and everything project-specific lives
in a script the project owns.

Built on [`adnanh/webhook`](https://github.com/adnanh/webhook). Nothing here is a
bespoke listener.

## Why this exists

Projects were polling registries to notice new images. Polling costs latency
(minutes) and, in at least one case, the poller could not actually recreate a
container on its host and bricked it instead. Webhooks invert it: the registry
tells you, immediately, and the action is a script you can read.

## Runtime neutrality

The listener never touches a container runtime. It executes a command. Whether
your script runs `docker compose`, `podman-compose`, `systemctl`, `kubectl`, or
`make` is your business, and this image is unchanged either way.

That matters for projects aiming at upstream adoption, where "we picked whatever
our host happened to run" is not an acceptable answer.

## Adopting it in a new project

**1. Write a deploy script.** It receives the webhook payload on stdin (if you
ask for it) and must be idempotent — assume it can fire twice for one push.

```bash
#!/usr/bin/env bash
set -euo pipefail
cd /srv/myproject
docker compose pull web
docker compose up -d web
curl -fsS --retry 5 --retry-delay 3 http://localhost:8080/healthz
```

**2. Write `hooks.json`.** One entry per event source. See
[`hooks/README.md`](hooks/README.md) for the registration convention and the
signature rules — read that before writing your own.

**3. Run the listener.** Copy `.env.example` to `.env`, fill it in, then:

```bash
docker compose up -d
```

**4. Point the event source at it.** GitHub: repo → Settings → Webhooks, content
type `application/json`, secret matching `GHCR_WEBHOOK_SECRET`. Quay: repository
→ Settings → Create Notification → Push to Repository → Webhook POST.

**5. Verify it rejects a bad request** before you trust it:

```bash
curl -i -X POST -H 'X-Hub-Signature-256: sha256=deadbeef' \
  -H 'Content-Type: application/json' -d '{}' \
  http://localhost:9000/hooks/<your-hook-id>
```

That must not run your script. If it does, your trigger rule is wrong.

## What you are responsible for

- **Exposure.** This listens on plain HTTP. Terminate TLS in front of it — a
  tunnel, a reverse proxy, an ingress. Do not put it on the public internet raw.
- **Idempotency.** Registries retry. Your script will run twice.
- **Concurrency.** Two pushes close together mean two overlapping runs. If that
  is unsafe for you, take a lock in your script (`flock`).
- **Secrets.** Keep them in `.env`, keep `.env` out of git. `hooks.json` may
  reference them by environment variable.

## Design notes

**The image is built from upstream's release binary, not a prebuilt image.**
Upstream publishes no official container image, so the options were a
third-party publisher or packaging it ourselves. A third-party publisher is an
uncontrolled link in the deploy chain, which is the failure mode this whole
effort came from. The binary is pinned by version and sha256 for amd64 and
arm64; see the header comment in [`Dockerfile`](Dockerfile) for how to bump it.

**The listener runs unprivileged and is given nothing by default.** A project
whose script must drive the host's container runtime has to grant that
explicitly — see "Reaching the container runtime" in
[`hooks/README.md`](hooks/README.md). This is the one place where "generic
listener" meets "must restart a container on the host", and it is deliberately
the adopting project's decision rather than a default baked in here.

## Status

Reference implementation, first real deployment is herbaria's `int`. If you are
adopting this second, expect the conventions in `hooks/README.md` to still be
soft — say so in an issue rather than working around them quietly.
