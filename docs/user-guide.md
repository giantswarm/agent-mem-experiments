# Shared agent memory: user guide

This guide is for people who connect their coding agent (Claude Code) to the shared memory
of this PoC. Part 1 shows how the parts work together. Part 2 tells you what to install, how
to connect with your token from 1Password, and how to check it.

Admins: to add a user or a team, see [Enrolling Cartographer users](enrollment.md). To run
qmd, see [qmd](qmd.md).

## Part 1: how it works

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

### Where the knowledge is stored

| Store | What it holds | Who writes it |
|---|---|---|
| `giantswarm/agent-mem-experiments-kb`, branch `kb` | The Cartographer KB `gs-memory`: markdown pages in maps (`data/<map>/`) | Only the Cartographer server, one git commit per write |
| qmd's volume on the cluster | A read-only clone of that branch, with a search index and embeddings | Only qmd |
| `giantswarm/agent-memory`, branch `main` | The company's central agent memory, used by the gs-memory plugin | The gs-memory plugin on your laptop, through `git push` |
| 1Password | Your Cartographer token | You and the admin who enrolled you |

The KB was filled from `giantswarm/agent-memory` with
[`scripts/import`](../scripts/import/README.md). An operator runs that import; it does not
run by itself, so a fact pushed to `agent-memory` does not appear in Cartographer by itself.

### Cartographer

[Cartographer](https://github.com/BeppeTemp/cartographer) serves the KB `gs-memory` over
MCP. Your agent reads and writes pages with its tools (`search`, `graph_context`,
`concept_read`, `concept_write`, `concept_batch`, ...).

- **Maps.** A map is a top-level folder of the KB: `company`, `people`, `topics`, one
  `team-<slug>` per team, and customer maps. Everyone reads every map.
- **Write roles.** You write your team's map and `topics`; an admin can grant more maps,
  often `company` and `people`. Customer maps and other teams' maps are admin-only: the
  server refuses your writes there.
- **Every write is a git commit** on branch `kb`, with your user id in a `Cartographer-Token`
  trailer. The server checks the write (links, index entries, orphans) before it commits,
  and refuses a write that would add a finding.
- **The KB's own rules** are in its `instructions.md`. Cartographer sends them to your agent;
  the `kb_guide` tool returns them on demand.

Your agent can use Cartographer in two ways:

- **MCP tools only.** Your agent calls the tools when it decides to.
- **Cartographer skills and hooks**, installed by `cartographer connect`. The skills are
  procedures for larger jobs, for example `cartographer-kb-ingest` (merge one source into the
  KB) and `cartographer-kb-answer` (answer from the KB with sources). The hooks run
  `cartographer sync` at session start, which keeps the skills up to date, and show write
  findings after each tool call.

### qmd

Cartographer's `search` is keyword-only. [qmd](https://github.com/tobi/qmd) searches the
same pages by meaning as well as by keywords:

1. It clones branch `kb` read-only and re-indexes it every 5 minutes.
2. It sends changed pages to OpenAI `text-embedding-3-small` for their embeddings. Your
   queries also go to OpenAI.
3. It serves the `query`, `get` and `multi_get` tools over MCP.

qmd never writes. A result `gs-memory/<map>/<page>.md` is the Cartographer page
`<map>/<page>`: find a page with qmd, then read or change it with Cartographer. A page
written just now is in qmd after the next sync, within about 5 minutes.

### The gs-memory plugin

The `gs-memory` plugin of the [giantswarm/claude-code](https://github.com/giantswarm/claude-code)
marketplace manages three tiers of memory: your personal `remember` vault, Claude Code's
per-project memory, and the central `giantswarm/agent-memory` repository. Its skills write
to the central tier through a local clone:

- `/gs-memory:capture` saves one fact for the team or the company now.
- `/gs-memory:pipeline`, about once a week, mines your `remember` vault and stages proposals
  that you approve in one batch.
- `/gs-memory:recall` searches all tiers.

The plugin commits to `main` of `giantswarm/agent-memory` and pushes at once. It does not
use Cartographer or qmd.

### Access and your token

You have one personal Cartographer token. It works for Cartographer and for qmd:

- The Envoy Gateway checks it for qmd in an `x-api-key` header. Cartographer checks it in an
  `Authorization: Bearer` header.
- The token decides your write roles and your name in the commits.
- When an admin removes your token, you lose access to both servers.

The admin who enrolled you put the token in a 1Password item and shared it with you.
[`scripts/cartographer-mcp-headers.sh`](../scripts/cartographer-mcp-headers.sh) reads it
from there each time Claude Code connects, so the token is never written to
`~/.claude.json`.

## Part 2: enroll and start

### 1. Get enrolled

Ask a PoC admin to enroll you. You get a 1Password item with your token, and write access to
your team's map. Admins follow [Enrolling Cartographer users](enrollment.md).

### 2. Install the tools

| For | Install | Check |
|---|---|---|
| Cartographer and qmd | [1Password CLI](https://developer.1password.com/docs/cli/get-started/) `op`, with the desktop app integration on | `op vault list` |
| | `jq`, `curl` | `jq --version` |
| | Claude Code with `claude mcp add-json` | `claude --version` |
| | A clone of this repository, for the script | `ls scripts/cartographer-mcp-headers.sh` |
| Cartographer skills and hooks (optional) | `cartographer` from the [releases](https://github.com/BeppeTemp/cartographer/releases), checked against `sha256sums.txt` | `cartographer --version` |
| gs-memory plugin | The `remember` plugin ([install](https://github.com/remember-md/remember#claude-code)), and `gh` or SSH with push access to `giantswarm/agent-memory` | `gh api repos/giantswarm/agent-memory -q .full_name` |

qmd needs nothing extra: the same token and script.

### 3. Find your token in 1Password

The script reads the token with a 1Password secret reference, `op://<vault>/<item>/<field>`.
To get it: open the item in the 1Password app, open the menu of the field with the token,
and select **Copy Secret Reference**. Then set it in your shell for the next steps:

```bash
REF='op://<vault>/<item>/<field>'        # the reference you copied
S=$PWD/scripts/cartographer-mcp-headers.sh   # run this in your clone of this repository
```

Without a second argument, the script reads `op://Employee/Cartographer/credential`.

### 4. Check the token

The script prints the header, and these commands show only the header names:

```bash
"$S" bearer "$REF" | jq -c keys      # ["Authorization"]
"$S" x-api-key "$REF" | jq -c keys   # ["x-api-key"]
```

Then send an MCP `initialize` request to each server. The headers go to `curl` on stdin, so
the token is not on a command line:

```bash
init='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"check","version":"0"}}}'
check() {  # check <bearer|x-api-key> <url>
  "$S" "$1" "$REF" | jq -r 'to_entries[] | "\(.key): \(.value)"' |
    curl -s -o /dev/null -w "%{http_code}  $2\n" -X POST "$2" -H @- \
      -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' -d "$init"
}
check bearer    'https://cartographer.operations.awsprod.gigantic.io/mcp/routed?kbs=gs-memory'
check x-api-key https://qmd.operations.awsprod.gigantic.io/mcp
```

`200` for both means your token works. `401` means that the server does not know the token:
check the reference, or ask the admin if your enrollment is merged and the pod restarted.

### 5. Connect Cartographer

Choose one way. The script path in the config must be absolute: Claude Code runs a
user-scope helper from `~/.claude`.

**MCP tools only:**

```bash
claude mcp remove gs-memory -s user 2>/dev/null
claude mcp add-json --scope user gs-memory "$(jq -cn --arg h "$S bearer $REF" '{
  type: "http", url: "https://cartographer.operations.awsprod.gigantic.io/mcp/routed?kbs=gs-memory",
  headersHelper: $h}')"
```

**With the Cartographer skills and hooks.** `cartographer connect` needs the token once, to
download the skills. Give it to that one command only:

```bash
TOK=$(op read "$REF")
CARTOGRAPHER_TOKEN="$TOK" cartographer connect --agents claude --kb gs-memory \
  --server-url https://cartographer.operations.awsprod.gigantic.io/mcp \
  --auth --token-env CARTOGRAPHER_TOKEN --no-input
unset TOK
```

It writes the skills to `~/.claude/skills/`, the hooks to `~/.claude/settings.json`, a
block to `~/.claude/CLAUDE.md`, and an MCP server `cartographer` whose header reads
`$CARTOGRAPHER_TOKEN`. Claude Code does not have that variable, so change the server to use
the script. Close all Claude Code sessions first:

```bash
cp -p ~/.claude.json ~/.claude.json.bak
jq --arg h "$S bearer $REF" '.mcpServers.cartographer |= (
    del(.headers.Authorization) | .headersHelper = $h
    | if .headers == {} then del(.headers) else . end)' ~/.claude.json.bak > ~/.claude.json
```

`cartographer connect` also keeps a copy of the token in `~/.cartographer-token` (mode
`0600`). The hook at session start uses it for `cartographer sync`, which keeps the skills
up to date. Choose one:

- Keep the file. Your skills update by themselves; the token is on your disk in one file.
- Delete it (`rm ~/.cartographer-token`). 1Password is then the only copy; the sync at
  session start fails without a message, and you run the `cartographer connect` command
  above again to update the skills.

### 6. Connect qmd

```bash
claude mcp remove qmd -s user 2>/dev/null
claude mcp add-json --scope user qmd "$(jq -cn --arg h "$S x-api-key $REF" '{
  type: "http", url: "https://qmd.operations.awsprod.gigantic.io/mcp",
  headersHelper: $h}')"
```

### 7. Check the connection

```bash
claude mcp get gs-memory   # or: claude mcp get cartographer
claude mcp get qmd
```

Both must show `Status: ✔ Connected`. A Claude Code session that was open before keeps its
old configuration: start a new one.

Then make sure that no copy of the token is left from an older set-up. The result should
be empty, apart from `~/.cartographer-token` if you kept it:

```bash
grep -rlF -f <(op read --no-newline "$REF") ~/.claude.json* ~/.claude/backups/ ~/.cartographer-token 2>/dev/null
```

Replace the token in the files this finds, or delete those backups. A clipboard manager can
also keep the token in its history. If you exported a token variable in a shell, close that
shell.

### 8. Set up the gs-memory plugin (optional)

In Claude Code:

```
/plugin marketplace add giantswarm/claude-code
/plugin install gs-memory@giantswarm
/gs-memory:init
```

`/gs-memory:init` clones `giantswarm/agent-memory` to `~/.claude/gs-memory/clone`, checks
that you can push, and finds your team. Run `/gs-memory:pipeline` about once a week.

### 9. Use it

- **Find a page.** Ask your agent in plain words. It uses qmd for questions and
  Cartographer's `search` (a few keywords) or `graph_context` for exact terms. qmd's
  `query` tool needs typed sub-queries and `rerank: false`; a plain `query` string fails,
  because the server has no local model:

  ```json
  {
    "searches": [
      { "type": "lex", "query": "usage packages" },
      { "type": "vec", "query": "how is the number of usage packages of a customer calculated" }
    ],
    "rerank": false,
    "limit": 10
  }
  ```

  qmd always returns its closest pages, also when none of them answers the question. Read a
  result with Cartographer's `concept_read` before you rely on it.

- **Save a fact for the team.** Ask your agent to write it to your team's map or to `topics`
  in Cartographer. Link a new page from an existing page in the same `concept_batch`, or the
  write is refused as an orphan. Your agent does not call `log_append`: in this PoC it needs
  the admin token.

- **Give feedback.** Note what was useful, what was noise and what was missing, and tell the
  PoC team.

## Troubleshooting

- **A server does not connect after a restart.** Claude Code stops a `headersHelper` after
  10 seconds. When 1Password is locked, `op read` waits for your approval, and the first
  call can take longer than that. Unlock 1Password, then run `/mcp` and reconnect.
- **`401` from a server.** Run the check in step 4. If it also gives `401`, the token in
  1Password is not the one the server knows: ask your admin.
- **A write is refused on a page you can read.** Your token cannot write that map. Write to
  your team's map or `topics`, or ask an admin for access.
- **The token is back in `~/.claude.json`.** A Claude Code session that started with an old
  configuration can write it back when it saves the file. Close all sessions, then repeat
  step 5 or 6.
