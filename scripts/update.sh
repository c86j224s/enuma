#!/bin/sh
# Only advance a clean deployment checkout. Re-read the updated Makefile.
set -eu
fail() { printf '%s\n' "$*" >&2; exit 1; }
branch=$(git symbolic-ref --quiet --short HEAD) || fail 'Detached HEAD'
expected=${DEPLOY_BRANCH:-main}
remote=${DEPLOY_REMOTE:-origin}
[ "$branch" = "$expected" ] || fail "Expected branch $expected"
[ "$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}')" = "$remote/$branch" ] ||
  fail "Expected upstream $remote/$branch"
check_clean() {
  changes=$(git status --porcelain --untracked-files=normal)
  [ -z "$changes" ] || fail 'Local changes present. Use a clean deployment checkout.'
}
check_clean
old=$(git rev-parse HEAD)
git fetch --no-tags "$remote" "refs/heads/$branch"
new=$(git rev-parse 'FETCH_HEAD^{commit}')
git merge-base --is-ancestor "$old" "$new" || fail 'Local commits or diverging history'
check_clean
[ "$old" = "$(git rev-parse HEAD)" ] || fail 'HEAD changed during fetch'
git merge --ff-only "$new"
[ "$new" = "$(git rev-parse HEAD)" ] || fail 'Unexpected revision'
check_clean
printf 'Source %s -> %s\n' "$old" "$new"
exec make deploy SERVICE_UPDATE=1
