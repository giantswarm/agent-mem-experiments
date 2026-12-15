# How the shared agent memory works

The parts of this PoC, where each one keeps its data, and how agents read and write it. To
connect your agent, see the [user guide](user-guide.md).

```mermaid
flowchart LR
  subgraph laptop["Your laptop"]
    agent["Claude Code"]
    cskills["Cartographer skills + hooks<br/>(cartographer connect)"]
    gskills["gs-memory plugin skills<br/>(capture, recall, pipeline)"]
    helper["scripts/cartographer-mcp-headers.sh"]
    op[("1Password<br/>your token")]
    clone[("~/.claude/gs-memory/clone")]
  end

  subgraph cluster["gazelle / operations"]
    gw["Envoy Gateway<br/>checks the token"]
    carto["Cartographer<br/>MCP, per-map write roles"]
    qmd["qmd<br/>MCP, read-only search"]
    openai["OpenAI embeddings"]
  end

  kbrepo[("giantswarm/agent-mem-experiments-kb<br/>branch kb")]
  amrepo[("giantswarm/agent-memory<br/>branch main")]

  agent --> cskills & gskills
  agent -- "MCP: search, read, write" --> gw
  helper -- "op read" --> op
  agent -. "headersHelper on connect" .-> helper
  gw -- "Authorization: Bearer" --> carto
  gw -- "x-api-key" --> qmd
  carto -- "one commit per write" --> kbrepo
  kbrepo -- "clone + re-index every 5 min" --> qmd
  qmd --- openai
  gskills -- "git commit + push" --> clone --> amrepo
  amrepo -. "scripts/import (operator, not automatic)" .-> kbrepo
```

## Where the knowledge is stored

| Store | What it holds | Who writes it |
|---|---|---|
| `giantswarm/agent-mem-experiments-kb`, branch `kb` | The Cartographer KB `gs-memory`: markdown pages in maps (`data/<map>/`) | Only Cartographer, one git commit per write |
| qmd's volume on the cluster | A read-only clone of that branch, with a search index and embeddings | Only qmd |
| `giantswarm/agent-memory`, branch `main` | The company's central agent memory | The gs-memory plugin on your laptop, with `git push` |
| 1Password | Your Cartographer token | You and the admin who enrolled you |

An operator filled the KB from `giantswarm/agent-memory` once, with
[`scripts/import`](../scripts/import/README.md). The import does not run by itself: a fact
pushed to `agent-memory` does not appear in Cartographer.

## Cartographer

[Cartographer](https://github.com/BeppeTemp/cartographer) serves the KB `gs-memory` over
MCP. Agents read and write pages with its tools: `search`, `graph_context`, `concept_read`,
`concept_write`, `concept_batch` and others.

- **Maps.** A map is a top-level folder of the KB: `company`, `people`, `topics`, one
  `team-<slug>` per team, and customer maps. Everyone reads every map.
- **Write roles.** You write your team's map and `topics`. An admin can give you more maps.
  Customer maps and the maps of other teams are admin-only.
- **Every write is a git commit** on branch `kb`, with your user id in a
  `Cartographer-Token` trailer. Before it commits, the server checks the write for broken
  links, missing index entries and orphan pages, and refuses a write that adds one.
- **The KB's own rules** are in its `instructions.md`. The server sends them to your agent,
  and the `kb_guide` tool returns them on demand.

An agent uses Cartographer in one of two ways:

- **MCP tools only.** The agent calls the tools when it decides to.
- **Skills and hooks**, installed by `cartographer connect`. The skills are procedures for
  larger jobs, for example `cartographer-kb-ingest` (merge a source into the KB) and
  `cartographer-kb-answer` (answer from the KB with sources). A hook at session start runs
  `cartographer sync`, which keeps the skills up to date. A hook after each tool call shows
  the write findings.

## qmd

Cartographer's `search` finds keywords only. [qmd](https://github.com/tobi/qmd) also
searches the same pages by meaning:

1. It clones branch `kb` read-only and re-indexes it every 5 minutes.
2. It sends changed pages, and your queries, to OpenAI `text-embedding-3-small`.
3. It serves the `query`, `get` and `multi_get` tools over MCP.

qmd never writes. A result `gs-memory/<map>/<page>.md` is the Cartographer page
`<map>/<page>`: find a page with qmd, then read or change it with Cartographer. A new page
appears in qmd within about 5 minutes. Operator details: [qmd](qmd.md).

## The gs-memory plugin

The `gs-memory` plugin of the [giantswarm/claude-code](https://github.com/giantswarm/claude-code)
marketplace manages three tiers: your personal `remember` vault, Claude Code's per-project
memory, and the central `giantswarm/agent-memory` repository. It writes to the central tier
through a local clone, commits to `main` and pushes at once:

- `/gs-memory:capture` saves one fact for the team or the company.
- `/gs-memory:pipeline`, about once a week, mines your `remember` vault for proposals that
  you approve in one batch.
- `/gs-memory:recall` searches all tiers.

The plugin does not use Cartographer or qmd.

## Your token

You have one personal Cartographer token for both servers:

- Cartographer reads it from an `Authorization: Bearer` header. The Envoy Gateway checks it
  for qmd in an `x-api-key` header.
- It sets your write roles and your name in the commits.
- An admin keeps it in the `cartographer-tokens` Secret (see [enrollment](enrollment.md)).
  When the admin removes it, you lose access to both servers.

[`scripts/cartographer-mcp-headers.sh`](../scripts/cartographer-mcp-headers.sh) gives the
token to Claude Code each time it connects, so `~/.claude.json` does not keep it. If
`CARTOGRAPHER_TOKEN` is set, the script uses it. Else the script reads the token from 1Password and keeps it for 12 hours in a cache file that only you can
read: `$XDG_RUNTIME_DIR/cartographer-token-<number>`. On Linux that folder is in memory, and
the system clears it when you log out. Without `XDG_RUNTIME_DIR` (for example on macOS) the
file goes to `$TMPDIR` or `/tmp`, and stays there until you remove it. 1Password asks for approval at most once in 12
hours, not at each start of Claude Code.
