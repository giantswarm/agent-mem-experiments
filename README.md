[![CircleCI](https://dl.circleci.com/status-badge/img/gh/giantswarm/agent-mem-experiments/tree/main.svg?style=svg)](https://dl.circleci.com/status-badge/redirect/gh/giantswarm/agent-mem-experiments/tree/main)
[![OpenSSF Scorecard](https://api.securityscorecards.dev/projects/github.com/giantswarm/agent-mem-experiments/badge)](https://securityscorecards.dev/viewer/?uri=github.com/giantswarm/agent-mem-experiments)

# agent-mem-experiments

A proof of concept of shared memory for coding agents (Claude Code, Claude Desktop,
Gemini) across Giant Swarm teams. It started with two candidate servers on the
`operations` workload cluster of `gazelle`. Since 2026-12-10 it continues with
Cartographer, plus qmd for semantic search; agentmemory is
[turned off](https://github.com/giantswarm/workload-clusters-fleet/pull/2490).

| Component | What it is | Endpoint |
|---|---|---|
| [Cartographer](https://github.com/BeppeTemp/cartographer) v0.31.0 | Git-backed OKF markdown wiki served over MCP, with per-map write roles | `https://cartographer.operations.awsprod.gigantic.io/mcp/routed` |
| [qmd](https://github.com/tobi/qmd) 2.9.0 | Read-only semantic search (BM25 + OpenAI embeddings) over the Cartographer KB, over MCP | `https://qmd.operations.awsprod.gigantic.io/mcp` |
| [agentmemory](https://github.com/rohitg00/agentmemory) 0.9.35 | Memory server with hybrid search over captured sessions | off |

This is an experiment, not a supported app. No company content lives in this public
repository: the import runs on a laptop and writes straight to the server or its KB.

```
Dockerfile                        server image: agentmemory 0.9.35, iii 0.25.1, state + http workers; qmd 2.9.0
helm/agent-mem-experiments/       one chart, one component per release (agentmemory | cartographer | qmd)
scripts/agentmemory-smoke-test.sh end-to-end checks against an agentmemory server
scripts/kb-bootstrap.sh           turns giantswarm/agent-mem-experiments-kb into a Cartographer KB (once)
scripts/import/                   imports the screened sample, or all of agent-memory, into the servers
scripts/qmd-deploy-key.sh         creates qmd's read-only deploy key of the KB and its Secret (once)
scripts/cartographer-mcp-headers.sh  headersHelper: reads your Cartographer token from 1Password
docs/qmd.md                       qmd: how it runs, deploying, connecting, searching
docs/how-it-works.md              users: how memories are written, read and kept in git
docs/user-guide.md                users: enrolling and connecting your agent, with the token from 1Password
docs/chart-conventions.md         how the chart is laid out and the platform rules it follows
```

## How it is deployed

CI publishes the chart and the image to `gsoci.azurecr.io` (the chart's `appVersion` is
the image tag). [workload-clusters-fleet](https://github.com/giantswarm/workload-clusters-fleet)
installs it three times on `gazelle/operations` with Flux, one release per component:

- release `agentmemory`, now with `agentmemory.enabled: false`, so it runs no pod. Its
  Secret `agentmemory` stays, as qmd reads `OPENAI_API_KEY` from it;
- release `cartographer`, `cartographer.enabled: true`, Secrets `cartographer-tokens`
  (`TOKEN_<ID>` per user) and `cartographer-credentials` (`default.ssh`, `known_hosts`,
  `audit.key`);
- release `qmd`, `qmd.enabled: true`, Secrets `qmd-git` (read-only deploy key), `agentmemory`
  (`OPENAI_API_KEY`) and `cartographer-tokens` (the API keys the gateway checks).

The Secrets are SOPS-encrypted in the fleet repository. Cartographer and qmd sit behind the
`giantswarm-default` Envoy Gateway (HTTPRoute, TLS at the gateway) and accept traffic only
from it; every request needs a bearer token.

Both pods pass Pod Security Standards "restricted", run as UID 1000 with a read-only root
filesystem, one replica with `Recreate` on a 5 Gi volume.

### agentmemory (off)

The data PVC is kept, so `agentmemory.enabled: true` in the fleet values brings the server
back with its memories. The chart, the image and `scripts/agentmemory-smoke-test.sh` still
support it.

### Cartographer

One KB, `gs-memory`, cloned from `giantswarm/agent-mem-experiments-kb` (private) over SSH
with a deploy key. Every write is a commit on branch **`kb`**: the repository's `main` is
protected by the Giant Swarm rulesets (PR reviews), so the server never writes there.

Maps mirror the source areas; teams are flat because a map is a top-level directory:

| Map | Writers |
|---|---|
| `topics` | everyone |
| `team-<slug>` | the members of that team |
| `company`, `people`, `customer-*`, maps of closed teams | users with the map in their `writeMaps` |

Admins write every map, and everyone reads the whole KB. The current users, teams and
`writeMaps` are values (`cartographer.auth`) in
[workload-clusters-fleet](https://github.com/giantswarm/workload-clusters-fleet/blob/main/management-clusters/gazelle/organizations/giantswarm-production/workload-clusters/operations/apps/agent-mem-experiments/cartographer-configmap.yaml);
a new user needs a `TOKEN_<ID>` key and a restart, see
[Enrolling Cartographer users](docs/enrollment.md).
`log_append` (the session log) needs whole-KB access, so it is refused for non-admin tokens;
that is expected in this PoC.

### qmd

Semantic search over the Cartographer KB, read-only: it clones the `kb` branch, re-indexes
every five minutes and embeds changed pages with `text-embedding-3-small`. It runs no local
model, so agents pass typed sub-queries and `rerank: false`. The gateway checks the user's
Cartographer token in an `x-api-key` header. See [qmd](docs/qmd.md).

## First-time set-up (operator)

1. **KB repository.** Add a deploy key with write access to `giantswarm/agent-mem-experiments-kb`,
   then turn it into a KB on branch `kb` (needs the `cartographer` v0.31.0 binary from the
   [release](https://github.com/BeppeTemp/cartographer/releases/tag/v0.31.0), checked against
   `sha256sums.txt`):

   ```bash
   scripts/kb-bootstrap.sh --cartographer ./cartographer --dry-run
   scripts/kb-bootstrap.sh --cartographer ./cartographer
   ```

2. **Fleet.** Merge the workload-clusters-fleet pull request with the HelmReleases and the
   SOPS Secrets. Check both pods are ready on `gazelle/operations`.

3. **Import the sample** with [`scripts/import`](scripts/import/README.md): 33 screened files
   from `company/`, `topics/` and `teams/`; nothing from `customers/` or `people/`. Skip its
   agentmemory step. To migrate all of agent-memory into Cartographer instead, see its
   [full migration](scripts/import/README.md#full-migration).

## Connecting your agent (testers)

You get your own Cartographer token privately; qmd uses the same one. Keep it in 1Password;
never commit it or paste it into a chat. Admins create the token as described in
[Enrolling Cartographer users](docs/enrollment.md).

To connect Cartographer and qmd, follow the [user guide](docs/user-guide.md). It keeps your
token out of `~/.claude.json`: 1Password holds it, and a local cache file keeps a copy for up
to 12 hours. [How it works](docs/how-it-works.md) shows how the parts work together.

### Cartographer

**Claude Code:** see the [user guide](docs/user-guide.md).

**Claude Desktop.** Custom connectors take OAuth only, and Cartographer has bearer tokens,
so use a local stdio bridge (not yet tested):

```json
{
  "mcpServers": {
    "gs-memory": {
      "command": "npx",
      "args": ["-y", "mcp-remote", "https://cartographer.operations.awsprod.gigantic.io/mcp/routed",
               "--header", "Authorization:${AUTH_HEADER}"],
      "env": { "AUTH_HEADER": "Bearer <your Cartographer token>" }
    }
  }
}
```

### qmd

**Claude Code:** see the [user guide](docs/user-guide.md). How to search it:
[qmd, Searching](docs/qmd.md#searching).

### What to try

- Ask your agent about something in the sample (Kyverno PSS and debug pods, Flux multi-tenancy,
  muster workflows), once with Cartographer and once with qmd, and check which search
  answers better.
- Save a fact from your session into your team's map or `topics`. Try writing to another
  team's map: it must be refused.
- Note what was useful, what was noise and what was missing.

## Development

See [docs/chart-conventions.md](docs/chart-conventions.md). After changing `values.yaml`,
regenerate `values.schema.json` and the chart README with pre-commit
(`pre-commit run -a`). `ci/ci-values.yaml` renders the components for the CI checks.
