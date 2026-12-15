# User guide: connect your agent to the shared memory

Connect Claude Code to Cartographer and qmd with your token from 1Password, and optionally
set up the gs-memory plugin. For how the parts work together, see
[How the shared agent memory works](how-it-works.md).

## 1. Get enrolled

Ask a PoC admin to enroll you. You get write access to your team's map and a 1Password item
with your Cartographer token. Admins follow [Enrolling Cartographer users](enrollment.md).

## 2. Install the tools

For Cartographer and qmd:

- [1Password CLI](https://developer.1password.com/docs/cli/get-started/) `op`, with the
  desktop app integration on. Check with `op vault list`.
- `jq`, and `curl` 7.55 or later.
- Claude Code, with `claude mcp add-json`.
- A clone of this repository, for `scripts/cartographer-mcp-headers.sh`.

Only for the Cartographer skills and hooks (step 6): the `cartographer` binary from the
[releases](https://github.com/BeppeTemp/cartographer/releases). Check it against
`sha256sums.txt`.

Only for the gs-memory plugin (step 8): the
[`remember` plugin](https://github.com/remember-md/remember#claude-code), and push access to
`giantswarm/agent-memory` with `gh` or SSH.

## 3. Set your token reference

The script reads the token from a 1Password secret reference, `op://<vault>/<item>/<field>`.
In the 1Password app, open your item. Open the menu of the token field, and select
**Copy Secret Reference**. In your clone of this repository, set these for the next steps:

```bash
HELPER="$PWD/scripts/cartographer-mcp-headers.sh"
REF='op://<vault>/<item>/<field>'    # the reference you copied

# The headersHelper command, quoted for the shell that Claude Code runs it in.
helper_cmd() { jq -rn --arg s "$HELPER" --arg k "$1" --arg r "$REF" '[$s, $k, $r] | @sh'; }
```

Without a reference, the script reads `op://Employee/Cartographer/credential`. The script
keeps the token for 12 hours in a cache file, `$XDG_RUNTIME_DIR/cartographer-token-<number>`
(else in `$TMPDIR`, else in `/tmp`). To read 1Password again, remove the cache:

```bash
rm "${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}"/cartographer-token-*
```

If `CARTOGRAPHER_TOKEN` is set and not empty in the environment that starts Claude Code, the
script uses its value. It then does not read 1Password or the cache.

## 4. Check the token

```bash
"$HELPER" bearer "$REF" | jq -c keys      # ["Authorization"]
"$HELPER" x-api-key "$REF" | jq -c keys   # ["x-api-key"]
```

Then send an MCP `initialize` request to each server. `curl` reads the header from stdin, so
the token is not on a command line:

```bash
check() {  # check <bearer|x-api-key> <url>
  "$HELPER" "$1" "$REF" | jq -r 'to_entries[] | "\(.key): \(.value)"' |
    curl -s -o /dev/null -w "%{http_code}  $2\n" -X POST "$2" -H @- \
      -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
      -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"check","version":"0"}}}'
}
check bearer    'https://cartographer.operations.awsprod.gigantic.io/mcp/routed?kbs=gs-memory'
check x-api-key https://qmd.operations.awsprod.gigantic.io/mcp
```

`200` from both servers means that your token works. `401` means that the server does not
know the token: check the reference, or ask your admin if the enrollment is rolled out.

## 5. Connect Cartographer and qmd

```bash
add_mcp() {  # add_mcp <name> <bearer|x-api-key> <url>
  claude mcp remove "$1" -s user 2>/dev/null
  claude mcp add-json --scope user "$1" "$(jq -cn --arg u "$3" --arg h "$(helper_cmd "$2")" \
    '{type: "http", url: $u, headersHelper: $h}')"
}
add_mcp gs-memory bearer 'https://cartographer.operations.awsprod.gigantic.io/mcp/routed?kbs=gs-memory'
add_mcp qmd x-api-key https://qmd.operations.awsprod.gigantic.io/mcp
```

The server `gs-memory` gives your agent the Cartographer tools. For the skills and hooks as
well, do step 6 in place of the `gs-memory` line.

## 6. Optional: Cartographer skills and hooks

`cartographer connect` needs the token once, to download the skills. This command gives it
the token for that one command only:

```bash
claude mcp remove gs-memory -s user 2>/dev/null   # connect adds its own server, "cartographer"
CARTOGRAPHER_TOKEN="$(op read "$REF")" cartographer connect --agents claude --kb gs-memory \
  --server-url https://cartographer.operations.awsprod.gigantic.io/mcp \
  --auth --token-env CARTOGRAPHER_TOKEN --no-input
```

It writes the skills to `~/.claude/skills/`, hooks to `~/.claude/settings.json`, a block to
`~/.claude/CLAUDE.md`, and an MCP server `cartographer` with the header
`Authorization: Bearer ${CARTOGRAPHER_TOKEN}`. Claude Code does not have that variable.
Close all Claude Code sessions, then change the server to use the script:

```bash
cp -p ~/.claude.json ~/.claude.json.bak
jq --arg h "$(helper_cmd bearer)" '.mcpServers.cartographer |= (
    del(.headers.Authorization) | .headersHelper = $h
    | if .headers == {} then del(.headers) else . end)' ~/.claude.json.bak > ~/.claude.json
```

`cartographer connect` also writes the token to `~/.cartographer-token` (mode `0600`). The
hook at session start uses that file to update the skills. Your machine can then keep the
token in two files apart from 1Password:

| File | Written by | Removed by |
|---|---|---|
| `~/.cartographer-token` | `cartographer connect` | you only: `rm ~/.cartographer-token` |
| `$XDG_RUNTIME_DIR/cartographer-token-<number>`, else in `$TMPDIR` or `/tmp` | the script, at each 1Password read | `rm` as in step 3. Logout or reboot clears it only in `$XDG_RUNTIME_DIR` (tmpfs). After 12 hours the script ignores it and writes a new one. |

For `~/.cartographer-token`, choose one:

- Keep the file. Your skills stay up to date, and your disk has one copy of the token.
- Delete it. The cache file of the script still keeps a copy until you remove it, or until
  logout if it is in `$XDG_RUNTIME_DIR`. The hook fails without a message, and you run
  `cartographer connect` again to update the skills.

## 7. Check the connection

```bash
claude mcp get gs-memory   # or "cartographer", after step 6
claude mcp get qmd
```

Both must show `Status: ✔ Connected`. A Claude Code session that was open before keeps its
old configuration: start a new one.

Then find copies of the token from an older set-up:

```bash
if op read "$REF" >/dev/null; then
  grep -rlF -f <(op read --no-newline "$REF") ~/.claude.json* ~/.claude/backups/ ~/.cartographer-token 2>/dev/null
  echo "search done"
fi
```

The command shows each file that holds the token, then `search done`. If it does not show
`search done`, 1Password did not give the token and the search did not run. Remove the token
from each file it shows, apart from `~/.cartographer-token` if you keep it. The search does
not look at the script's cache file, which holds the token on purpose. Also clear the
token from your clipboard history, and close shells where you exported it.

## 8. Optional: the gs-memory plugin

In Claude Code:

```
/plugin marketplace add giantswarm/claude-code
/plugin install gs-memory@giantswarm
/gs-memory:init
```

`/gs-memory:init` clones `giantswarm/agent-memory` to `~/.claude/gs-memory/clone`, checks
that you can push, and finds your team. Run `/gs-memory:pipeline` about once a week.

## Use it

- **Find a page.** Ask your agent. It uses qmd for questions in plain words, and
  Cartographer's `search` or `graph_context` for exact terms. qmd needs typed sub-queries
  and `rerank: false`: see [qmd, Searching](qmd.md#searching). qmd always returns its closest
  pages, also when none of them answers. Read a result with `concept_read` before you rely
  on it.
- **Save a fact for the team.** Ask your agent to write it to your team's map or to
  `topics`. A new page must get a link from an existing page in the same `concept_batch`, or
  Cartographer refuses it as an orphan. `log_append` needs the admin token in this PoC.
- **Give feedback.** Tell the PoC team what was useful, what was noise and what was missing.

## Troubleshooting

- **A server does not connect.** Claude Code stops a `headersHelper` after 10 seconds. When
  the cache is empty or older than 12 hours and 1Password is locked, `op read` waits for
  your approval and can take longer. Unlock 1Password, then reconnect with `/mcp`.
- **`401` from a server.** Remove the cache (step 3), then do the check in step 4. If it
  still gives `401`, the server does not know the token in 1Password: ask your admin.
- **A write is refused on a page that you can read.** Your token cannot write that map.
  Write to your team's map or `topics`, or ask an admin for access.
- **The token is back in `~/.claude.json`.** A session that started with an old
  configuration can write it back when it saves the file. Close all sessions, then do
  step 5 or 6 again.
