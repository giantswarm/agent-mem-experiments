# qmd: semantic search over the Cartographer KB

Cartographer's search is keyword-only. [qmd](https://github.com/tobi/qmd) adds search by
meaning over the same pages: it clones the KB's `kb` branch read-only, indexes it with BM25
and with embeddings from an OpenAI-compatible API, and serves the results over MCP.
Cartographer stays the place where pages are written, permissions are enforced and lint runs;
qmd only reads.

A qmd result is a path, `gs-memory/<map>/<page>.md`. It is the Cartographer concept
`<map>/<page>`: find a page with qmd, read or edit it with Cartographer.

## How it runs

Release `qmd` of the chart, `qmd.enabled: true`, on `gazelle/operations`. One pod:

| Container | What it does |
|---|---|
| `init` | Copies the config to the data volume, clones the KB, indexes and embeds it, so the server starts on an index. A failed first pass does not block the server. |
| `server` | `qmd mcp --http` on port 8181. |
| `sync` | Every `qmd.syncIntervalSeconds` (300): shallow fetch of the branch, `qmd update` (re-index), `qmd embed` (only pages whose content changed). |

- **Embeddings**: `text-embedding-3-small` through the OpenAI API, with the key from the
  `agentmemory` Secret (`OPENAI_API_KEY`). Every page of the KB is sent to the API, customer
  pages included; queries are too.
- **No local models.** qmd's query expansion and reranking need local GGUF models. The image
  has neither the models nor llama.cpp, so a call that needs one fails at once with an error
  that names `node-llama-cpp`. Searches pass typed sub-queries and `rerank: false` (below).
- **Access**: the qmd server has no authentication. The gateway checks an API key in the
  `x-api-key` header (an Envoy Gateway `SecurityPolicy`) against the `cartographer-tokens`
  Secret, so a user's Cartographer token is also their qmd key, and removing a user from that
  Secret removes both. Only `/mcp` and `/health` are routed.
- **Git**: a read-only deploy key of `giantswarm/agent-mem-experiments-kb`, Secret `qmd-git`
  (`ssh`, `known_hosts`).
- The pod passes Pod Security Standards "restricted": UID 1000, read-only root filesystem,
  a 2 Gi volume for the clone, the index, the config and the cache. Its network policy lets in
  the gateway only, and lets out DNS, SSH and HTTPS.

## Deploying

1. Merge the chart change and promote its release.
2. Open the fleet pull request (HelmRelease `operations-qmd` and its values) and, on its
   branch, create the deploy key and its Secret. You need admin rights on the KB repository,
   `gh`, `sops` and `gpg`:

   ```bash
   cd workload-clusters-fleet && git switch <the qmd branch>
   ../agent-mem-experiments/scripts/qmd-deploy-key.sh --fleet .
   git push
   ```

   The script adds the public key as a read-only deploy key, encrypts the private key and
   GitHub's host keys (taken from GitHub's API) into `qmd-git-secret.enc.yaml`, lists it in
   the kustomization and commits. The private key exists unencrypted only in a temporary
   directory it removes.
3. Merge the fleet pull request. Then check the gateway enforces the key:

   ```bash
   U=https://qmd.operations.awsprod.gigantic.io
   curl -s -o /dev/null -w '%{http_code}\n' $U/health                                  # 401
   curl -s -o /dev/null -w '%{http_code}\n' -H "x-api-key: wrong" $U/health            # 401
   curl -s -o /dev/null -w '%{http_code}\n' -H "x-api-key: $CARTOGRAPHER_TOKEN" $U/health  # 200
   ```

   A `200` without a key means the SecurityPolicy is not applied: take the route down
   (`qmd.httpRoute.enabled: false`) until it is.

## Connecting your agent

Claude Code, with your Cartographer token:

```bash
claude mcp add --transport http --scope user qmd \
  https://qmd.operations.awsprod.gigantic.io/mcp \
  --header "x-api-key: <your Cartographer token>"
```

## Searching

qmd's `query` tool takes 1 to 10 typed sub-queries. Always pass them, and `rerank: false`:

```json
{
  "searches": [
    { "type": "lex", "query": "usage packages dashboard" },
    { "type": "vec", "query": "how is the number of usage packages of a customer calculated" },
    { "type": "hyde", "query": "The Resource Usage dashboard counts usage packages from..." }
  ],
  "rerank": false,
  "limit": 10
}
```

- `lex`: a few keywords, exact names, abbreviations (BM25).
- `vec`: the question in natural language (embedding search).
- `hyde`: optional, a short passage that would answer it (embedding search).
- `intent`: optional, what you are looking for and what to avoid.

A plain `query` string, or `rerank` left at its default `true`, needs a local model and fails.
Use `get` or `multi_get` to read a result, or Cartographer's `concept_read` with
`<map>/<page>`.

## Operating it

```bash
kubectl -n agent-mem-experiments logs deploy/qmd -c sync      # "sync: <commit> indexed" per pass
kubectl -n agent-mem-experiments logs deploy/qmd -c server    # one line per request
kubectl -n agent-mem-experiments exec deploy/qmd -c server -- qmd status
```

- A page written in Cartographer is searchable in qmd after the next sync, within about
  five minutes.
- Changing `qmd.embedding.model`, `baseUrl`, `dimensions` or `revision` changes the vector
  space: run `kubectl -n agent-mem-experiments exec deploy/qmd -c sync -- qmd embed --force`
  once after the rollout.
- Each embedding call is one attempt with a 30-second timeout and no retry. A failed pass is
  logged and repeated at the next interval.
