#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'

# Synchronizes the vendored plugin.proto with the mcpd-proto tag recorded in PROTO_VERSION.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION_FILE="${REPO_ROOT}/PROTO_VERSION"
VENDORED_PROTO="${REPO_ROOT}/src/MozillaAI.Mcpd.Plugins.Sdk/proto/plugin.proto"

usage() {
    cat >&2 <<USAGEEOF
Usage: $(basename "$0") <check|update>

  check   Exit non-zero if the vendored proto differs from the recorded tag.
  update  Overwrite the vendored proto with the recorded tag.
USAGEEOF
}

mode="${1:-}"
case "$mode" in
    check | update) ;;
    *)
        usage
        exit 2
        ;;
esac

# Run protoc rather than look for it. An installed protoc that cannot execute, such as one built
# for another architecture, satisfies a presence test and then fails inside the parse.
if ! protoc --version > /dev/null 2>&1; then
    echo "protoc could not be run." >&2
    echo "Both modes parse the downloaded schema, so a working protoc is required." >&2
    exit 1
fi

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

# The download gets a directory of its own, so the import root this parse adds holds nothing else.
# A shared temporary directory would put every file there on protoc's import search path.
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
download="${work}/plugin.proto"

# Branch on the HTTP status rather than curl's exit status, which varies with the flags in use.
# A transport failure reports no status, which curl writes as 000.
http_code="$(curl -sSL --proto '=https' --proto-redir '=https' \
    --retry 3 --retry-connrefused --max-time 60 --retry-max-time 120 \
    --write-out '%{http_code}' --output "$download" "$url")" || http_code="000"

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
# protoc parses an empty file without complaint, so the emptiness test comes first.
if [[ ! -s "$download" ]]; then
    echo "The proto source returned an empty body for tag ${tag}." >&2
    exit 1
fi

# Parse the body instead of matching its text, which accepts a schema truncated mid-declaration.
# NOTE: A schema truncated at a declaration boundary still parses, so this tests shape, not completeness.
if ! parse_errors="$(protoc --descriptor_set_out=/dev/null -I"$work" "$download" 2>&1)"; then
    # The cause may be the body or the local toolchain, so report the condition and let protoc attribute it.
    echo "Could not parse the body served for tag ${tag}." >&2
    echo "protoc reported:" >&2
    echo "$parse_errors" >&2
    exit 1
fi

if [[ "$mode" == "update" ]]; then
    mkdir -p "$(dirname "$VENDORED_PROTO")"
    cat "$download" > "$VENDORED_PROTO"
    echo "Vendored proto set to ${tag}."
    exit 0
fi

if [[ ! -f "$VENDORED_PROTO" ]]; then
    echo "The vendored proto is missing at ${VENDORED_PROTO}." >&2
    echo "Run '$(basename "$0") update' to fetch ${tag}." >&2
    exit 1
fi

diff_status=0
diff -u "$VENDORED_PROTO" "$download" || diff_status=$?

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
