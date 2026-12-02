#!/bin/sh
# A new version.txt on main becomes a pre-release, a test build, so nobody else gets a build before it is confirmed on
# a phone. Once it is, it is made a release, the same files, for everyone:
#     gh release edit v<version> -R Seifonyx/Alcyone --prerelease=false --latest
# After harness/package.sh, from the repository's root, with GH_TOKEN and GITHUB_REPOSITORY set:
#     sh harness/publish.sh <commit>
# Used by the workflow's ci job and by the keeper (harness/keeper.sh).
set -eu
SHA=$1
v=$(tr -d '\r\n ' < version.txt)
if gh release view "v$v" -R "$GITHUB_REPOSITORY" >/dev/null 2>&1; then echo "v$v is already released"; exit 0; fi
# The notes people read: whats-new.md's section for this version; without one, a line that says as much as a store's.
notes=$(awk -v v="## $v" '$0 == v {on = 1; next} on && /^## / {exit} on {print}' whats-new.md 2>/dev/null | sed '/./,$!d')
[ -n "$notes" ] || notes=$(printf '### Improved\n- Performance and stability improvements.')
if ! gh release create "v$v" Alcyone.ipa -R "$GITHUB_REPOSITORY" --prerelease --target "$SHA" --title "Alcyone $v" \
    --notes "$notes"; then
    gh release view "v$v" -R "$GITHUB_REPOSITORY" >/dev/null 2>&1 || exit 1
    echo "v$v was published by another run meanwhile"
fi
echo "published v$v (a test build, pre-release)"
