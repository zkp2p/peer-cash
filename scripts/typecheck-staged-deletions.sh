#!/usr/bin/env sh
# Pre-commit follow-up to lint-staged (run by .husky/pre-commit). lint-staged
# never passes deleted paths to tasks, so a commit that only deletes or renames
# a module would skip tsc and could leave a dangling import. This typechecks
# each TypeScript project that loses a TS/JS/JSON path - the old path of a
# rename counts as a deletion - against the staged Git index exported to a
# temporary directory. Detection uses Git pathspecs, which match raw paths, so
# no rendered (C-quoted) filename is ever parsed. The working tree, unstaged
# changes and the stash are not touched.
set -eu

root=$(git rev-parse --show-toplevel)
cd "$root"
demo=demo/appclip-sar-demo

if git rev-parse --verify --quiet HEAD >/dev/null; then
  base=HEAD
else
  base=$(git hash-object -t tree /dev/null)
fi

# deletes SCOPE [PATHSPEC...]: succeed when the index deletes a TS/JS/JSON path
# under SCOPE (a directory prefix ending in /, or empty for the whole repo).
deletes() {
  scope=$1
  shift
  for ext in ts tsx mts cts js mjs cjs json; do
    set -- "$@" ":(glob)$scope**/*.$ext"
  done
  status=0
  git diff --cached --quiet --no-renames --diff-filter=D "$base" -- "$@" || status=$?
  case $status in
    0) return 1 ;;
    1) return 0 ;;
    *) exit "$status" ;;
  esac
}

check_root=false
check_demo=false
if deletes '' ":(exclude)$demo/"; then check_root=true; fi
if deletes "$demo/"; then check_demo=true; fi

if [ "$check_root" = false ] && [ "$check_demo" = false ]; then
  exit 0
fi

snapshot=$(mktemp -d)
trap 'rm -rf "$snapshot"' EXIT
trap 'exit 1' HUP INT TERM
git checkout-index --all --prefix="$snapshot/"

# Typecheck one project from the snapshot with that project's own installed
# dependencies and pinned TypeScript.
typecheck() {
  if [ ! -x "$root/$1/node_modules/.bin/tsc" ]; then
    echo "Missing $1/node_modules; run bun install --frozen-lockfile in ./$1" >&2
    exit 1
  fi
  ln -s "$root/$1/node_modules" "$snapshot/$1/node_modules"
  echo "Typechecking staged deletions in $1"
  (cd "$snapshot/$1" && ./node_modules/.bin/tsc --noEmit -p tsconfig.json)
}

if [ "$check_root" = true ]; then typecheck .; fi
if [ "$check_demo" = true ]; then typecheck "$demo"; fi
