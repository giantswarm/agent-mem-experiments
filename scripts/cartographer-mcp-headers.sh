#!/usr/bin/env bash
# headersHelper for the Cartographer and qmd MCP servers of the PoC.
#
# Reads your Cartographer token from 1Password at connect time and prints the HTTP
# header that the server needs, as the JSON object Claude Code expects:
#
#   cartographer-mcp-headers.sh bearer    [op-ref]  -> {"Authorization": "Bearer <token>"}
#   cartographer-mcp-headers.sh x-api-key [op-ref]  -> {"x-api-key": "<token>"}
#
# op-ref is a 1Password secret reference; the default is
# op://Employee/Cartographer/credential. The token never lands in ~/.claude.json, in
# your shell environment or on a command line.
#
# A non-empty $CARTOGRAPHER_TOKEN wins: the script then reads neither 1Password nor the
# cache, and writes no cache.
#
# So that 1Password does not ask on every Claude Code start, the token is cached for
# 12 hours in a 0600 file in $XDG_RUNTIME_DIR (a per-user tmpfs on Linux, cleared at
# logout), else $TMPDIR, else /tmp. Remove the cache to read 1Password again:
#   rm "${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}"/cartographer-token-*
#
# Set-up and troubleshooting: docs/user-guide.md.

set -euo pipefail
umask 077

usage() { echo "usage: $(basename "$0") bearer|x-api-key [op://vault/item/field]" >&2; exit 2; }

case "${1:-}" in
  bearer)    header="Authorization"; prefix="Bearer " ;;
  x-api-key) header="x-api-key";     prefix="" ;;
  *) usage ;;
esac
ref="${2:-op://Employee/Cartographer/credential}"

cache="${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/cartographer-token-$(printf %s "$ref" | cksum | cut -d' ' -f1)"
# -O: in a shared /tmp, never trust a file that another user created.
if [ -n "${CARTOGRAPHER_TOKEN:-}" ]; then
  token="$CARTOGRAPHER_TOKEN"
elif [ -s "$cache" ] && [ -O "$cache" ] && [ -n "$(find "$cache" -mmin -720)" ]; then
  token="$(cat "$cache")"
else
  token="$(op read --no-newline "$ref")"
  [ -n "$token" ] || { echo "empty token from $ref" >&2; exit 1; }
  # Write and rename, so a parallel start never reads half a file; a failed cache is not an error.
  tmp="$(mktemp "$cache.XXXXXX")" && printf %s "$token" > "$tmp" &&
    { mv -f "$tmp" "$cache" 2>/dev/null || rm -f "$tmp"; } || true
fi

# jq escapes the value, so the output is always valid JSON; stdin keeps the token off jq's argv.
printf %s "$prefix$token" | jq -Rsc --arg h "$header" '{($h): .}'
