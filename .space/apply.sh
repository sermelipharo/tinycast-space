#!/bin/bash
# Applies every patch in .space/patches onto a pristine upstream checkout, in name order.
# --3way falls back to a merge when the context drifted, so only a real conflict fails.
# With SPACE_COMMIT=1 (the sync and release workflows) every patch becomes its own commit, carrying
# the files it needs, so one feature can be read, reverted or
# cherry-picked alone. The rewrites further down stay uncommitted for the caller's final commit:
# patches are made against untouched upstream files, and a rewrite between two patches could
# change the lines a later one expects.
# With SPACE_REFRESH=1 as well (the sync), each patch is then re-cut from its own commit; see
# refresh_patch.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

# Nothing is derived any more: upstream's Xcode project lists Tinycast/ and Tests/ as folders, so an
# added source file needs no project edit (before #2141 it was regenerated with XcodeGen), and the
# extension runtime bundle is gone with the runtime (#2143).
derive() { :; }

# Subject from the file name, body from the patch's row in .space/README.md.
commit_patch() {
  local name="${1##*/}" body
  name="${name%.patch}"
  body="$(grep -F "| \`patches/$name.patch\` |" .space/README.md | sed -E 's/^\| `[^`]+` \| (.*) \|$/\1/' || true)"
  git add -A -- . ':(exclude).space' ':(exclude,glob).github/workflows/space-*.yml'
  git commit -q -m "tinycast-space ${name%%-*}: $(echo "${name#*-}" | tr '-' ' ')" ${body:+-m "$body"}
}

# The patch again, cut from the commit just made: context from today's upstream, and blob ids that
# main's history keeps. The next run's --3way then finds every preimage and merges lines upstream has
# moved since. A patch cut against an older upstream names blobs main no longer carries, so git falls
# back to a plain apply that needs every context line verbatim — CI's "lacks the necessary blob".
# The derived files stay out, as when the patch was written.
refresh_patch() {
  git diff --no-color --binary --full-index HEAD~1 HEAD -- . \
    . > "$1"
}

for patch in .space/patches/*.patch; do
  echo "applying ${patch##*/}"
  git apply --3way --whitespace=nowarn "$patch"
  if [ "${SPACE_COMMIT:-}" = 1 ]; then
    derive
    commit_patch "$patch"
    if [ "${SPACE_REFRESH:-}" = 1 ]; then refresh_patch "$patch"; fi
  fi
done
[ "${SPACE_COMMIT:-}" = 1 ] || derive

# Optional rewrites: wherever upstream links its releases page (the Changelog menu item and
# whatever comes next), point it here. Nothing to rewrite is not an error.
{ grep -rlF --include='*.swift' 'github.com/abue-ammar/tinycast/releases' Tinycast || true; } | while read -r file; do
  echo "rewriting releases link in $file"
  sed -i.bak 's#github\.com/abue-ammar/tinycast/releases#github.com/sermelipharo/tinycast-space/releases#g' "$file"
  rm -f "$file.bak"
done

# The fork's own README; upstream's is kept verbatim beside it, marked as the original project's.
{
  printf '%s\n\n' "> **This is the original Tinycast README, kept verbatim.** Its install instructions, contact email, Discord and donation links belong to [abue-ammar/tinycast](https://github.com/abue-ammar/tinycast), not to this fork — see the fork's [README](README.md)."
  cat README.md
} > README.upstream.md
cp .space/README.fork.md README.md

# The system-action harness pins the catalog's size to a literal, and patch 0007 adds one action.
# A rewrite rather than a patch hunk: upstream bumps that number whenever it adds an action, and a
# hunk on the same line would conflict every time.
# Upstream named it system-action-test until fd3c32f and moved it to Swift Testing in 36d0ff7;
# releases of older tags still have the older names.
for t in Tests/SystemActionTests.swift Tests/system-action-test.swift; do
  [ -f "$t" ] || continue
  sed -i.bak -E 's/actions\.count == [0-9]+, "catalog contains all [0-9]+ agreed actions"/actions.count == SystemAction.ID.allCases.count, "catalog covers the agreed actions"/' "$t"
  rm -f "$t.bak"
done
t=Tests/TinycastTests/SystemActions/SystemActionTests.swift
if [ -f "$t" ]; then
  sed -i.bak -E 's/SystemActionCatalog\.all\.count == [0-9]+\)/SystemActionCatalog.all.count == SystemAction.ID.allCases.count)/' "$t"
  rm -f "$t.bak"
fi

# Patch 0011's theme core is read by Theme.swift, which several harnesses compile on their own, so
# list it beside Theme.swift wherever it appears. A rewrite: a harness upstream adds later is covered.
# Only tags before upstream 36d0ff7 have run-tests.sh; the TinycastTests target links the app instead.
if [ -f Tinycast/Features/Settings/RaycastThemeCore.swift ] && [ -f Scripts/run-tests.sh ]; then
  sed -i.bak 's#Tinycast/DesignSystem/Theme\.swift#& Tinycast/Features/Settings/RaycastThemeCore.swift#g' \
    Scripts/run-tests.sh
  rm -f Scripts/run-tests.sh.bak
fi

# Patch 0011 redraws themed colors through observation, which needs each ramp token computed on read
# rather than stored once: `static let x = ramp(dark: …)` becomes `static var x: Color { ramp(dark: …) }`. A
# rewrite, so upstream retuning or adding a token never conflicts with a hunk. Only the `dark:` ramp is
# the Color token; IconTile's `ramp(0x…, 0x…)` gradients (upstream b11b060) stay as they are.
if [ -f Tinycast/Features/Settings/RaycastThemeCore.swift ]; then
  sed -E -i.bak 's/^( +)static let ([A-Za-z0-9_]+) = ramp\((dark:.*)\)$/\1static var \2: Color { ramp(\3) }/' \
    Tinycast/DesignSystem/Theme.swift
  rm -f Tinycast/DesignSystem/Theme.swift.bak
fi
