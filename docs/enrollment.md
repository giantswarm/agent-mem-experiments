# Enrolling Cartographer users

Every Cartographer user has a personal bearer token. The token decides who wrote what
(the `Cartographer-Token` trailer of each commit on the `kb` branch) and which maps the
user may write. This page is for the PoC admin who adds, removes or rotates a user.

Nothing here goes into this repository: the token Secret and the user list live in
[workload-clusters-fleet](https://github.com/giantswarm/workload-clusters-fleet).

| What | Where |
|---|---|
| Tokens, one key `TOKEN_<ID>` per user | `operations-out-of-band/agent-mem-experiments/cartographer-tokens-secret.enc.yaml` (SOPS) |
| Users, teams and write maps | `operations/apps/agent-mem-experiments/cartographer-configmap.yaml`, `cartographer.auth` |

Both paths are under
`management-clusters/gazelle/organizations/giantswarm-production/workload-clusters/`.

## Access model

- Every token reads the whole KB.
- An `admin: true` user writes everything.
- A `readOnly: true` user writes nothing.
- Everyone else writes `topics` (`cartographer.auth.sharedWriteMaps`), the map of each of
  their teams (`team-<slug>`), and the maps listed in their `writeMaps`.

The user id is lowercase kebab-case (`jane`, `jane-doe`); its token key is `TOKEN_` plus
the id upper-cased with `-` as `_` (`TOKEN_JANE_DOE`).

## You need

- A clone of workload-clusters-fleet and the right to open pull requests there (one
  approval is required).
- `sops` and `gpg`. Encrypting needs only the public operations key, which is in the repo.
- `kubectl` access to the `operations` workload cluster of gazelle, to read the tokens that
  are already there.
- A 1Password item per user to hand the token over.

## Add a user with the script

[`scripts/cartographer-add-user.sh`](../scripts/cartographer-add-user.sh) does steps 2 to 5
below in your fleet clone. A team member gets write access to their team's
map, `company`, `people` and `topics`; a read-only user to nothing.

```bash
# a team member; a team that is not in the list yet is added
scripts/cartographer-add-user.sh --fleet ../workload-clusters-fleet --user jane --team octopus --pr

# the same, and store the token in 1Password
scripts/cartographer-add-user.sh --fleet ../workload-clusters-fleet --user jane --team octopus \
  --op-vault '<a vault that jane can read>' --pr

# a read-only user
scripts/cartographer-add-user.sh --fleet ../workload-clusters-fleet --user reviewer --read-only --pr
```

- It reads the existing tokens from the Secret file when you hold the private key, otherwise
  from the cluster (`KUBE_CONTEXT` picks the kubectl context).
- The new token goes to 1Password with `--op-vault VAULT`: the script makes the API
  Credential item `cartographer-<id>`, with the token in the field `credential`, and shows its
  reference `op://VAULT/cartographer-<id>/credential`. Give the user access to the item and
  that reference. The user sets it as `REF` in step 3 of the [user guide](user-guide.md),
  and `scripts/cartographer-mcp-headers.sh` reads the token from it.
- The script checks the vault and the item name before it changes anything. If `op` fails at
  the end, the script gives you the token the other way.
- Without `--op-vault`, the token goes to `--token-file PATH` or to the clipboard. Hand it
  over in 1Password (step 6).
- The token is never committed in clear or put on a command line.
- For a new team it creates the map `team-<slug>` when `CARTOGRAPHER_ADMIN_TOKEN` is set;
  otherwise create it as in [A new team](#a-new-team).
- With `--pr`, the script makes the branch `cartographer-user-<id>` from `origin/main`, pushes
  it and opens a pull request for this one user.
- Without `--pr`, the script commits on the current branch of the clone, which must not be
  `main`. Run it once for each user, then push the branch and open one pull request:

  ```bash
  git -C ../workload-clusters-fleet switch -c cartographer-users origin/main
  for u in u1:t1 u2:t1; do
    scripts/cartographer-add-user.sh --fleet ../workload-clusters-fleet \
      --user "${u%%:*}" --team "${u#*:}" --op-vault '<vault>' || break
  done
  ```

  Use `--op-vault` in each run. If you cannot decrypt the Secret, the script reads the tokens
  from the cluster. The users that earlier runs added are not in the cluster yet, so the
  script reads their tokens from 1Password. Without `--op-vault`, the second run stops.

## Add a user by hand

1. **Pick the id and the team.** A team that has no `team-<slug>` map yet needs
   [a new team](#a-new-team) first.

2. **Create the token** and put it straight into a 1Password item shared with the user:

   ```bash
   openssl rand -hex 32
   ```

3. **Add the token to the Secret.** SOPS cannot change one value without the private key,
   so rebuild the file: read the existing tokens from the cluster and encrypt again with
   the public key. The repo's `.sops.yaml` picks the key from the path.

   ```bash
   cd workload-clusters-fleet
   D=management-clusters/gazelle/organizations/giantswarm-production/workload-clusters/operations-out-of-band/agent-mem-experiments
   gpg --import management-clusters/gazelle/.sops.keys/.sops.operations.asc

   get() { kubectl -n agent-mem-experiments get secret cartographer-tokens -o jsonpath="{.data.$1}" | base64 -d; }
   keys=$(kubectl -n agent-mem-experiments get secret cartographer-tokens -o go-template='{{range $k, $v := .data}}{{$k}} {{end}}')
   {
     printf '%s\n' '# Cartographer: one bearer token per user (TOKEN_<ID>, ids in cartographer.auth.users).' \
       'apiVersion: v1' 'kind: Secret' 'metadata:' '    name: cartographer-tokens' \
       '    namespace: agent-mem-experiments' 'type: Opaque' 'stringData:'
     for k in $keys; do printf '    %s: %s\n' "$k" "$(get "$k")"; done
     printf '    %s: %s\n' TOKEN_JANE '<the new token>'
   } > $D/cartographer-tokens-secret.enc.yaml
   sops --encrypt --in-place $D/cartographer-tokens-secret.enc.yaml
   ```

   Check that every value under `stringData` now starts with `ENC[` before you commit.

4. **Add the user** to `cartographer.auth.users` in the ConfigMap. Helm replaces lists, so
   the list holds every user, not only the new one. A read-only user is `readOnly: true`
   with no `teams` or `writeMaps`:

   ```yaml
   cartographer:
     auth:
       users:
         - id: admin
           admin: true
         - id: jane
           teams: [octopus]
           writeMaps: [company, people]
         - id: reviewer
           readOnly: true
         # ... every other user
   ```

5. **Open one pull request with both files.** After the merge, Flux applies the Secret and
   upgrades the release. The config change restarts the pod (the Deployment carries a
   checksum of the config), and the pod reads the tokens at start. Keep both changes in one
   pull request: the pod does not start without a `TOKEN_<ID>` key for each user, and it
   waits until the Secret has it.

6. **Hand over.** The user follows [Connecting your agent](../README.md#connecting-your-agent-testers)
   with their token, then checks it:

   ```bash
   U='https://cartographer.operations.awsprod.gigantic.io/mcp/routed?kbs=gs-memory'
   curl -s -o /dev/null -w '%{http_code}\n' -X POST "$U" \
     -H "Authorization: Bearer $CARTOGRAPHER_TOKEN" -H 'Content-Type: application/json' \
     -H 'Accept: application/json, text/event-stream' \
     -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"curl","version":"0"}}}'
   ```

   `200` means the token works, `401` that the server does not know it (yet).

## A new team

1. Add the slug to `cartographer.auth.teams` in the ConfigMap (the whole list, as for
   users). The chart then renders a role `team-<slug>` with write access to the map
   `team-<slug>`.
2. Create the map once, with the admin token. `kb` names the KB on the routed endpoint:

   ```bash
   U='https://cartographer.operations.awsprod.gigantic.io/mcp/routed?kbs=gs-memory'
   H=(-H "Authorization: Bearer $ADMIN_TOKEN" -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream')
   SID=$(curl -s -D - -o /dev/null "${H[@]}" -X POST "$U" -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"curl","version":"0"}}}' | awk -F': ' 'tolower($1)=="mcp-session-id"{print $2}' | tr -d '\r')
   curl -s "${H[@]}" ${SID:+-H "Mcp-Session-Id: $SID"} -X POST "$U" -d '{"jsonrpc":"2.0","method":"notifications/initialized"}' >/dev/null
   curl -s "${H[@]}" ${SID:+-H "Mcp-Session-Id: $SID"} -X POST "$U" \
     -d '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"map_create","arguments":{"kb":"gs-memory","name":"team-octopus","title":"Team Octopus"}}}'
   ```

   The map lands as a commit on `kb`. A new member's writes to it are refused until it
   exists.

## Remove a user

Remove the user from `cartographer.auth.users` and their key from the Secret (rebuild it as
in step 3, without that key), in one pull request. The token stops working when the pod
restarts with the new config.

## Rotate a token

Rebuild the Secret with a new value for that key (step 3) and merge it. The Secret alone
does not restart the pod, so restart it after Flux has applied the Secret:

```bash
kubectl -n agent-mem-experiments rollout restart deploy/cartographer
```

Until then the old token keeps working.
