#!/usr/bin/env bash
# Shows the latest upstream release and whether it is merged here.
# Needs gh (authenticated) and git. Run from the repo root.
set -eu
repo=zjs81/meshcore-open
git remote get-url upstream >/dev/null 2>&1 || git remote add upstream "https://github.com/$repo.git"
git fetch upstream --tags --quiet
tag=$(gh release view -R "$repo" --json tagName --jq .tagName)
echo "latest upstream release: $tag"
if git merge-base --is-ancestor "$tag" HEAD; then
  echo "merged: yes"
else
  echo "merged: no, $(git rev-list --count HEAD.."$tag") upstream commits to merge"
  echo "tag: $tag" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
fi
