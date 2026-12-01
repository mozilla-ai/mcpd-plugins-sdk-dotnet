#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'

# Synchronizes the vendored plugin.proto with the mcpd-proto tag recorded in PROTO_VERSION.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION_FILE="${REPO_ROOT}/PROTO_VERSION"
VENDORED_PROTO="${REPO_ROOT}/src/MozillaAI.Mcpd.Plugins.Sdk/proto/plugin.proto"

usage() {
    cat >&2 <<EOF
Usage: $(basename "$0") <check|update>

  check   Exit non-zero if the vendored proto differs from the recorded tag.
  update  Overwrite the vendored proto with the recorded tag.
EOF
}

mode="${1:-}"
case "$mode" in
    check | update) ;;
    *)
        usage
        exit 2
        ;;
esac

if [[ ! -f "$VERSION_FILE" ]]; then
    echo "PROTO_VERSION is missing at ${VERSION_FILE}." >&2
    exit 1
fi

tag="$(tr -d '[:space:]' < "$VERSION_FILE")"

# The tag is interpolated into a URL path, so reject any value that could move the fetch elsewhere.
if [[ ! "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "PROTO_VERSION must hold one mcpd-proto release tag, for example v0.1.2." >&2
    exit 1
fi

url="https://raw.githubusercontent.com/mozilla-ai/mcpd-proto/${tag}/plugins/v1/plugin.proto"

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT

if ! curl -fsSL --proto '=https' --proto-redir '=https' "$url" -o "$tmp"; then
    echo "Failed to download the proto for tag ${tag}." >&2
    echo "Check that ${tag} is a published mcpd-proto tag." >&2
    exit 1
fi

if [[ "$mode" == "update" ]]; then
    mkdir -p "$(dirname "$VENDORED_PROTO")"
    cat "$tmp" > "$VENDORED_PROTO"
    echo "Vendored proto set to ${tag}."
    exit 0
fi

if [[ ! -f "$VENDORED_PROTO" ]]; then
    echo "The vendored proto is missing at ${VENDORED_PROTO}." >&2
    echo "Run '$(basename "$0") update' to fetch ${tag}." >&2
    exit 1
fi

if diff -u "$VENDORED_PROTO" "$tmp"; then
    echo "Vendored proto matches ${tag}."
    exit 0
fi

echo >&2
echo "The vendored proto does not match ${tag}." >&2
echo "Run '$(basename "$0") update' to replace it, or correct PROTO_VERSION." >&2
exit 1
