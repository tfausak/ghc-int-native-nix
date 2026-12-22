#!/usr/bin/env bash
# Print the upstream release commit that a fork commit needs to become that
# release, or nothing if the fork already contains it.
#
# The haskell-wasm fork can lag upstream by just the "Prepare release" commit,
# which sets the version and RELEASE=YES. Applying that commit is only honest
# if it is the only thing missing, so this fails if the fork lacks any other
# commit of the release.
#
# Usage: release-commit.sh FORK_REPO FORK_COMMIT UPSTREAM_REPO RELEASE_TAG
set -euo pipefail

fail() { echo "FAIL: $*" >&2; exit 1; }

fork_repo=$1
fork_commit=$2
upstream_repo=$3
tag=$4

# Full commit history, but no trees or blobs.
repo=$(mktemp -d)
trap 'rm -rf "$repo"' EXIT
git init -q --bare "$repo"
cd "$repo"
git fetch -q --no-tags --filter=tree:0 "$fork_repo" "$fork_commit"
fork=$(git rev-parse 'FETCH_HEAD^{commit}')
git fetch -q --no-tags --filter=tree:0 "$upstream_repo" "refs/tags/$tag"
release=$(git rev-parse 'FETCH_HEAD^{commit}')

missing=$(git rev-list "$fork..$release")
if [[ -z "$missing" ]]; then
  echo "$fork already contains $tag" >&2
elif [[ "$missing" == "$release" ]]; then
  echo "$fork lacks only the release commit of $tag, $release" >&2
  echo "$release"
else
  git log --format='%h %s' "$fork..$release" >&2
  fail "$fork lacks more of $tag than its release commit (listed above)"
fi
