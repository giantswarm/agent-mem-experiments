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
# Set-up and troubleshooting: docs/user-guide.md.

set -euo pipefail

usage() { echo "usage: $(basename "$0") bearer|x-api-key [op://vault/item/field]" >&2; exit 2; }

case "${1:-}" in
  bearer)    header="Authorization"; prefix="Bearer " ;;
  x-api-key) header="x-api-key";     prefix="" ;;
  *) usage ;;
esac
ref="${2:-op://Employee/Cartographer/credential}"

token="$(op read --no-newline "$ref")"
[ -n "$token" ] || { echo "empty token from $ref" >&2; exit 1; }

# jq escapes the value, so the output is always valid JSON.
jq -cn --arg h "$header" --arg v "$prefix$token" '{($h): $v}'
