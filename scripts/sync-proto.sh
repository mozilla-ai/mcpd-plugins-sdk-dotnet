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

# NOTE: The tag is interpolated into a URL path. Any widening of this pattern must keep '/', '#' and
# '?' rejected, because each one moves the fetch to another repository or truncates the path.
# Requiring a release tag also rejects a branch name, so the pin cannot name a mutable ref.
if [[ ! "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "PROTO_VERSION must hold one mcpd-proto release tag, for example v0.1.2." >&2
    exit 1
fi

url="https://raw.githubusercontent.com/mozilla-ai/mcpd-proto/${tag}/plugins/v1/plugin.proto"

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT

# Branch on the HTTP status rather than curl's exit status, which varies with the flags in use.
# A transport failure reports no status, which curl writes as 000.
http_code="$(curl -sSL --proto '=https' --proto-redir '=https' \
    --retry 3 --retry-connrefused --max-time 60 --retry-max-time 120 \
    --write-out '%{http_code}' --output "$tmp" "$url")" || http_code="000"

case "$http_code" in
    200) ;;
    404)
        echo "No proto published for tag ${tag}." >&2
        echo "Check that ${tag} is a published mcpd-proto tag." >&2
        exit 1
        ;;
    000)
        echo "Could not reach the proto source for tag ${tag}." >&2
        exit 1
        ;;
    *)
        echo "The proto source returned status ${http_code} for tag ${tag}." >&2
        exit 1
        ;;
esac

# A successful status says the request was answered, not that the answer is a schema.
if [[ ! -s "$tmp" ]]; then
    echo "The proto source returned an empty body for tag ${tag}." >&2
    exit 1
fi

if ! grep -q '^syntax = "proto3";' "$tmp"; then
    echo "The proto source returned a body that is not a proto3 schema for tag ${tag}." >&2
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

diff_status=0
diff -u "$VENDORED_PROTO" "$tmp" || diff_status=$?

case "$diff_status" in
    0)
        echo "Vendored proto matches ${tag}."
        exit 0
        ;;
    1)
        echo >&2
        echo "The vendored proto does not match ${tag}." >&2
        echo "Run '$(basename "$0") update' to replace it, or correct PROTO_VERSION." >&2
        exit 1
        ;;
    *)
        # Neither copy was shown to be wrong, so do not suggest replacing one.
        echo "Could not compare the vendored proto with ${tag}." >&2
        exit 3
        ;;
esac
