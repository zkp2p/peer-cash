#!/usr/bin/env bash
# Usage: scripts/test-precommit-deletions.sh REF [REPO]
# Commits through the installed Husky pre-commit hook in a disposable clone of
# REF and checks the staged-deletion typecheck. node_modules (root and demo)
# are linked from $MODULES_ROOT (default REPO, default the current checkout).
set -euo pipefail

ref=${1:?usage: $0 REF [REPO]}
repo=$(cd "${2:-.}" && git rev-parse --show-toplevel)
modules=$(cd "${MODULES_ROOT:-$repo}" && pwd)
demo=demo/appclip-sar-demo
sha=$(git -C "$repo" rev-parse --verify "$ref^{commit}")

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git clone -q --no-hardlinks --no-checkout "$repo" "$work/clone"
cd "$work/clone"
git checkout -q --detach "$sha"
git config user.name precommit-test
git config user.email precommit-test@example.invalid
for dir in . "$demo"; do
  [ -x "$modules/$dir/node_modules/.bin/tsc" ] || { echo "missing $modules/$dir/node_modules" >&2; exit 1; }
  ln -s "$modules/$dir/node_modules" "$dir/node_modules"
done
printf 'node_modules\n' >>.git/info/exclude
node_modules/.bin/husky >/dev/null
[ "$(git config core.hooksPath)" = .husky/_ ] || { echo 'husky hook not installed' >&2; exit 1; }

fail() { echo "FAIL: $*" >&2; cat "$work/log" >&2; exit 1; }
commit() { git commit -q -m "$1" >"$work/log" 2>&1; }
reset() { git reset -q --hard "$1"; rm -f scratch.txt; }

# expect_ts2307 LABEL PATH: deleting PATH must be rejected with TS2307 while
# unstaged and untracked work survives and the deletion stays staged.
expect_ts2307() {
  local head; head=$(git rev-parse HEAD)
  echo local-edit >>README.md
  echo untracked >scratch.txt
  local before; before=$(git diff | git hash-object --stdin)
  git rm -q -- "$2"
  if commit "$1"; then fail "$1: commit succeeded"; fi
  grep -q TS2307 "$work/log" || fail "$1: no TS2307"
  [ "$(git rev-parse HEAD)" = "$head" ] || fail "$1: HEAD moved"
  [ "$(git diff | git hash-object --stdin)" = "$before" ] || fail "$1: unstaged edit changed"
  [ "$(cat scratch.txt)" = untracked ] || fail "$1: untracked file changed"
  ! git diff --cached --quiet --diff-filter=D -- ":(literal)$2" || fail "$1: deletion unstaged"
  echo "ok: $1"
  reset "$head"
}

expect_ts2307 'root deletion' src/client/createCashClient.ts
expect_ts2307 'demo deletion' "$demo/src/useDemo.ts"

quoted="$demo/src/q\"uote.ts"
echo 'export const quoted = 1;' >"$quoted"
echo "export { quoted } from './q\"uote';" >"$demo/src/quoteUser.ts"
git add -- "$quoted" "$demo/src/quoteUser.ts"
commit 'quoted fixture' || fail 'fixture commit rejected'
expect_ts2307 'quoted demo deletion' "$quoted"

git rm -q -- "$demo/src/quoteUser.ts"
commit 'harmless deletion' || fail 'harmless deletion rejected'
grep -q "Typechecking staged deletions in $demo" "$work/log" || fail 'harmless deletion skipped typecheck'
echo 'ok: harmless deletion'
