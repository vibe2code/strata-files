#!/usr/bin/env bash
# Merges an upstream release into the branch that is checked out.
#
#   macos15/sync-upstream.sh v0.9.3
#
# Exit 0 with a new merge commit when upstream's changes merge cleanly, and with nothing changed when the branch
# already has that release. Exit 3 with nothing changed when a file conflicts: the conflicting files are listed on
# standard output, one per line, after the line "conflicts:".
#
# .github/workflows always stays as this branch has it. Upstream's workflows sign with upstream's credentials and
# publish its website, and the token a workflow runs with may not push a change to a workflow file.
set -euo pipefail
cd "$(dirname "$0")/.."

tag=${1:-}
upstream=${UPSTREAM_URL:-https://github.com/cristipufu/strata-files.git}
if [[ ! "$tag" =~ ^v[0-9]+(\.[0-9]+){1,2}$ ]]; then
  echo "Pass an upstream release tag like v1.2.3." >&2; exit 2
fi
if ! git diff --quiet || ! git diff --cached --quiet; then
  echo "Commit or discard your changes first." >&2; exit 2
fi

git fetch --quiet --no-tags "$upstream" "+refs/tags/$tag:refs/upstream/$tag"
commit=$(git rev-parse --verify --quiet "refs/upstream/$tag^{commit}")
if git merge-base --is-ancestor "$commit" HEAD; then
  echo "This branch already has upstream $tag."
  exit 0
fi

git merge --no-ff --no-commit "$commit" >/dev/null 2>&1 || true
if ! git rev-parse --verify --quiet MERGE_HEAD >/dev/null; then
  echo "Upstream $tag could not be merged at all." >&2; exit 2
fi
git rm -r -q -f --cached --ignore-unmatch -- .github/workflows
rm -rf .github/workflows
git checkout -q HEAD -- .github/workflows

conflicts=$(git diff --name-only --diff-filter=U)
if [[ -n "$conflicts" ]]; then
  echo "conflicts:"
  echo "$conflicts"
  git merge --abort
  exit 3
fi
printf '%s\n' "$tag" > macos15/UPSTREAM_VERSION
git add macos15/UPSTREAM_VERSION
git commit -q -m "Merge upstream $tag"
echo "Merged upstream $tag."
