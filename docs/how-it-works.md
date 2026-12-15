# How the shared agent memory works

A memory is a short markdown page with a fact that an agent can use later. Examples are a
decision, a convention, or how a system works. When memories are shared, your agents and other
teams' agents can use them. This PoC keeps memories in git, and agents read and write them over
MCP. To connect your agent, see the [user guide](user-guide.md).

```mermaid
flowchart LR
  agent["Your agent"]
  carto["Cartographer<br/>MCP: read + write"]
  qmd["qmd<br/>MCP: search, read-only"]
  plugin["gs-memory plugin"]
  kb[("agent-mem-experiments-kb<br/>branch kb")]
  am[("agent-memory<br/>branch main")]

  agent -- "write" --> carto -- "1 commit per write" --> kb
  agent -- "write" --> plugin -- "git push" --> am
  agent -- "read" --> carto
  agent -- "search" --> qmd
  kb -- "re-index every 5 min" --> qmd
```

## 1. How storing memories works

There are two write paths. They write to different repositories. Nothing copies a memory from
one to the other automatically: an operator copied `agent-memory` into the KB once, with
[`scripts/import`](../scripts/import/README.md).

| | Cartographer | gs-memory plugin |
|---|---|---|
| Writes to | the KB `gs-memory`: `giantswarm/agent-mem-experiments-kb`, branch `kb` | `giantswarm/agent-memory`, branch `main` |
| How | MCP tools such as `concept_write` and `concept_batch` | `git commit` and `git push` from a clone on your laptop |
| When | when your agent decides to, or when a Cartographer skill tells it to | `/gs-memory:capture` (one fact), or `/gs-memory:pipeline` (a batch from your `remember` vault, about once a week) |
| Checks | the server refuses a write that adds a broken link, a missing index entry or an orphan page | none |
| Where you can write | your team's map (`team-<slug>`) and `topics`; other maps need an admin | everywhere, if you have push access |
| qmd finds it | yes | no |

You can use none, one or both:

- **None.** Your agent only reads, and you add nothing to the shared memory.
- **Cartographer only.** This is the path that this PoC tests.
- **gs-memory only.** This is the company's current central memory.
- **Both.** The two paths do not share data. Write each fact to only one of them. Two copies
  of a fact can become different.

## 2. How reading memories works

Two MCP servers read the KB. Both use your personal Cartographer token.

| | Cartographer | qmd |
|---|---|---|
| Finds pages by | keywords (`search`) and links between pages (`graph_context`) | meaning (`query` with `lex`, `vec` or `hyde` searches) |
| Reads a page with | `concept_read` | `get`, `multi_get` |
| Shows a new write | at once | after up to 5 minutes |
| Writes | yes | never |

Connect both servers. Ask your agent a question in plain words, and the agent selects the tools:

- To find a page when you do not know its words, the agent uses qmd.
- To read a page, follow its links or change it, the agent uses Cartographer.

The qmd result `gs-memory/<map>/<page>.md` is the Cartographer page `<map>/<page>`. For search
examples, see [qmd](qmd.md#searching).

Neither server reads `giantswarm/agent-memory`. To read it, use `/gs-memory:recall`.

## 3. How memories are stored in git

Each memory is one markdown file:

- **Cartographer:** `data/<map>/<page>.md` on branch `kb` of
  `giantswarm/agent-mem-experiments-kb`. Each write is one commit. The commit subject is the
  tool (`concept_write`). The `Cartographer-Token` trailer is the user id, and the `Reason`
  trailer tells why.
- **gs-memory:** a file in `giantswarm/agent-memory`. Each capture is one commit by your git
  identity.

To see what was written and when, read the git history. You need read access to the
repository. On GitHub, the commit list of the branch shows the same data.

```bash
git clone -b kb https://github.com/giantswarm/agent-mem-experiments-kb.git
cd agent-mem-experiments-kb
F='%h %ad %(trailers:key=Cartographer-Token,valueonly,separator=) %s: %(trailers:key=Reason,valueonly,separator=)'
git log --date=short --format="$F"                    # all writes
git log --date=short --format="$F" -- data/topics/    # the writes to one map
git log -p -- data/topics/<page>.md                   # each change to one page
```

To undo a write, ask an admin. Each write is one commit, so `git revert` removes it.
