# Hook registration convention

One hook per event source. The hook `id` **is** the URL path:
`POST /hooks/<id>`.

## Naming

```
<project>-<source>[-<purpose>]
```

- `herbaria-ghcr` — signed GitHub `registry_package` event
- `herbaria-quay-<random>` — unsigned Quay push (see below)
- `myproj-github-main` — signed GitHub `push` on a branch

Keep the project prefix. Multiple projects can share one listener, and the path
is the only thing distinguishing them.

## Trust tiers

Pick the strongest one your event source supports. They are not equivalent, and
the difference should be visible in the hook id.

### Tier 1 — HMAC signature (use this whenever possible)

GitHub signs every webhook with `X-Hub-Signature-256`. Verify it. `adnanh/webhook`
does this natively:

```json
{
  "id": "myproj-ghcr",
  "execute-command": "/config/scripts/deploy.sh",
  "command-working-directory": "/config",
  "command-timeout-seconds": 600,
  "response-message": "accepted",
  "trigger-rule": {
    "and": [
      { "match": {
          "type": "payload-hmac-sha256",
          "secret": "{{ getenv \"GHCR_WEBHOOK_SECRET\" }}",
          "parameter": { "source": "header", "name": "X-Hub-Signature-256" }
      }},
      { "match": {
          "type": "value",
          "value": "published",
          "parameter": { "source": "payload", "name": "action" }
      }},
      { "match": {
          "type": "value",
          "value": "registry_package",
          "parameter": { "source": "header", "name": "X-GitHub-Event" }
      }}
    ]
  }
}
```

The signature check alone is not enough. Match `X-GitHub-Event` and the payload
action so an unrelated signed webhook cannot trigger a deploy. For container
pushes, require `registry_package` with `action: published`. Configure the
GitHub webhook to send only `registry_package` events as an additional control.

### Tier 2 — unguessable path (only when the source cannot sign)

Quay does **not** sign its webhook payloads. It also does not publish a stable
source IP range — its workers run across all of AWS `us-east-1`, so an
allowlist that wide buys nothing real and is not worth building.

So the only control left is an unguessable path: put a long random segment in the
hook id.

```bash
openssl rand -hex 16   # -> e.g. 9f2c1d7a4b6e8035c1af92de7b40e6a1
```

```json
{
  "id": "myproj-quay-9f2c1d7a4b6e8035c1af92de7b40e6a1",
  "execute-command": "/config/scripts/deploy.sh",
  "command-working-directory": "/config",
  "response-message": "accepted"
}
```

**Be honest about what this is.** It is obscurity, not authentication. Anyone who
learns the URL can trigger your deploy script. It is acceptable only when
the script's worst case is "redeploys the current image", and only as a bridge to
a Tier 1 source. Treat the path like a credential: never in a PR description, an
issue, a screenshot, or a commit — reference it via `getenv` and keep the value
in `.env`.

If a Tier 2 hook outlives its migration plan, that is a problem to raise, not a
steady state to settle into.

## Reaching the container runtime

The listener runs unprivileged with no runtime access. If your script needs to
restart containers on the host, you must grant it deliberately. Two options:

**Mount the runtime socket** into the listener and install the matching CLI.
Note for rootless podman on SELinux hosts: the socket is labelled `user_tmp_t`
and a confined container cannot open it, so the service needs
`security_opt: [label=disable]`. Relabelling the socket does not survive — it is
podman-managed and recreated on restart.

**Or keep the script on the host** and have the hook trigger it there, leaving
the listener with no runtime access at all. Cleaner boundary, but needs a
host-side path (a systemd unit the hook starts, for instance).

Neither is imposed here. The first is fewer moving parts; the second is a
stronger boundary. Whichever you pick, write down why in your project's repo.

## Payload to the script

By default the script gets nothing. Pass what it needs explicitly:

```json
"pass-arguments-to-command": [
  { "source": "payload", "name": "package.package_version.container_metadata.tag.name" }
],
"pass-environment-to-command": [
  { "source": "payload", "name": "repository.full_name", "envname": "REPO" }
]
```

Prefer arguments and environment over `pass-file-to-command` — smaller surface,
and nothing left on disk.

Never interpolate payload values into a shell string. Treat every field as
attacker-controlled: a signed webhook proves *who sent it*, not that its contents
are safe.

## Response and timeouts

Set `"response-message"` so the source gets a fast 200 and does not retry while
your deploy is still running. `adnanh/webhook` runs the command detached from the
HTTP response unless you ask otherwise, so a slow deploy will not time the
webhook out — but a source that gets no answer *will* retry, which is another
reason the script must be idempotent.

Set `"command-timeout-seconds"` above the deploy script's normal maximum run
time. This stops a stalled registry pull or runtime command from accumulating
detached processes.

## What rejection actually looks like

Measured against `webhook` 2.8.3 with the Tier 1 rule above. **The HTTP status is
not a reliable signal — assert on whether your script ran.**

| request | HTTP | script executed |
|---|---|---|
| correct signature, matching event | 200 | yes |
| correct signature, non-matching event | **200** | no |
| absent signature header | **200** | no |
| wrong signature | 500 | no |
| `GET` instead of `POST` | 405 | — |
| unknown hook id | 404 | — |

The security behaviour is right — only a correctly-signed request for the right
event runs anything. But a rejected request commonly returns **200 with your
`response-message`**, because a trigger-rule that does not match is not an error
as far as `webhook` is concerned. A *malformed* signature returns 500 rather than
401/403.

So: when you verify a hook, check for a side effect (a marker file, a log line,
the container actually restarting). "It returned 200" proves nothing, and
"it returned 500" is what success at rejecting looks like.

## Checklist before you trust a hook

- [ ] Wrong signature is rejected — tested with a deliberately bad one, and
      confirmed by the script *not* running, not by the status code
- [ ] Unrelated event from the same source does not trigger it
- [ ] Script is idempotent; running it twice is harmless
- [ ] Command timeout exceeds a normal deploy but bounds a stalled deploy
- [ ] Script takes a lock if concurrent runs would be unsafe
- [ ] Health check gates success — "container is running" is not "container works"
- [ ] Failure is reported somewhere a human sees
- [ ] No secret or random path committed to git
