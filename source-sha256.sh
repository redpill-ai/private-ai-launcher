#!/usr/bin/env bash
# Print the SHA-256 source digest of a git commit:
#
#   source-sha256.sh <git-dir> <commit>
#
# A git commit id is a SHA-1 hash, so the launcher also checks this SHA-256
# digest of the commit's content (PRIVATE_AI_GATEWAY_SOURCE_SHA256). It is
# defined over git objects, so git version, config and .gitattributes do not
# change it. For every entry of `git ls-tree -r -z --full-tree <commit>`, in that
# (path-sorted) order, emit
#
#   <mode> SP <sha256 of the blob content> SP <path> NUL
#
# (a submodule entry has no blob, so it emits its commit id instead), and hash
# the concatenation with SHA-256.

set -euo pipefail

[ $# -eq 2 ] || { echo "usage: $0 <git-dir> <commit>" >&2; exit 2; }
dir=$1 commit=$2

# List the tree into a file first, so a git failure aborts the script instead of
# yielding the digest of a partial listing.
listing=$(mktemp)
trap 'rm -f "$listing"' EXIT
git -C "$dir" ls-tree -r -z --full-tree "$commit" >"$listing"
[ -s "$listing" ] || { echo "empty tree at $commit" >&2; exit 1; }

digest=$(
  while IFS= read -r -d '' entry; do
    meta=${entry%%$'\t'*} path=${entry#*$'\t'}
    read -r mode type oid <<<"$meta"
    if [ "$type" = blob ]; then
      hash=$(git -C "$dir" cat-file blob "$oid" | sha256sum) || exit 1
      hash=${hash%% *}
    else
      hash=$oid
    fi
    printf '%s %s %s\0' "$mode" "$hash" "$path"
  done <"$listing" | sha256sum
)
echo "${digest%% *}"
