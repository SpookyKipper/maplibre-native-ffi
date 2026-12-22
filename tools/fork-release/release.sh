#!/usr/bin/env bash
# Builds the patched presets, publishes their archives, and commits the pin that
# points at them, so an app can name this fork by git URL instead of a
# filesystem path in `hooks.user_defines.maplibre_native_ffi.local_build`.
#
# usage: tools/fork-release/release.sh --tag TAG [--version VERSION] [--no-push] PRESET...
#
# The version defaults to the one the tag of the engine release under test
# carries, because `maplibre_native` pins `maplibre_native_ffi` exactly: a Dart
# package that reports another version cannot be resolved by the app at all.
set -euo pipefail

tag=""
version="0.202612.5"
push=1
presets=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --tag) tag="${2:?--tag needs a value}"; shift 2 ;;
    --version) version="${2:?--version needs a value}"; shift 2 ;;
    --no-push) push=0; shift ;;
    -h | --help)
      echo "usage: release.sh --tag TAG [--version VERSION] [--no-push] PRESET..."
      exit 0
      ;;
    -*) echo "error: unknown option $1" >&2; exit 2 ;;
    *) presets+=("$1"); shift ;;
  esac
done

if [[ -z "$tag" || ${#presets[@]} -eq 0 ]]; then
  echo "usage: ${BASH_SOURCE[0]} --tag TAG [--version VERSION] [--no-push] PRESET..." >&2
  exit 2
fi

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"

for tool in mise gh python3; do
  command -v "$tool" >/dev/null || {
    echo "error: $tool is not on PATH" >&2
    exit 1
  }
done

# The patches under patches/mln-rs apply to the submodule worktree as a
# dependency pass, and the submodule keeps pointing at maplibre/mln-rs, so a
# build without one is a build of the engine unpatched. Both patches touch the
# source's tiles, which is the file they are checked by.
patched_path="crates/core/engine/src/tile_store/source_tiles.rs"
# A worktree that is missing, or that is still on the pinned files, carries
# none of the patches.
mln_patched() {
  [[ -e third_party/mln-rs/.git ]] &&
    ! git -C third_party/mln-rs diff --quiet HEAD -- "$patched_path"
}

echo "checking that patches/mln-rs is applied"
if ! mln_patched; then
  # The deps provider runs this same script, but only `mise deps`, `mise run`
  # and `mise exec` reach it: `mise install` skips every provider when no tool
  # changed, which leaves the submodule on the pinned files.
  echo "syncing the submodule worktree, which applies patches/mln-rs"
  "$root/tools/deps/sync-submodules"
  if ! mln_patched; then
    echo "error: the patches are not on third_party/mln-rs; run tools/deps/sync-submodules, then retry" >&2
    exit 1
  fi
fi

python3 tools/fork-release/write_pin.py --tag "$tag" --version "$version" "${presets[@]}"

assets=()
while IFS= read -r archive; do
  assets+=("$archive")
done < <(python3 - "$tag" <<'PY'
import json
import pathlib
import sys

pin = json.loads(pathlib.Path("bindings/dart/hook/native_release.json").read_text())
target = sys.argv[1]
if pin["tag"] != target:
    raise SystemExit(f"the pin names {pin['tag']}, not {target}")
for entry in pin["artifacts"]:
    print(f"build/packages/native/dist/{entry['archive']}")
PY
)

for archive in "${assets[@]}"; do
  [[ -f "$archive" ]] || {
    echo "error: $archive is pinned but not packaged" >&2
    exit 1
  }
done

# gh names no repository for a clone whose remote it has no default for, which
# it reports as "No default remote repository has been set", so name it here
# rather than depend on `gh repo set-default` having been run in this checkout.
url="$(git remote get-url origin 2>/dev/null || true)"
owner_repo="${url#*github.com[:/]}"
owner_repo="${owner_repo%.git}"
if [[ "$url" != *github.com* ]] || [[ "$owner_repo" != */* ]]; then
  echo "error: origin is not a github.com remote; name the fork with gh repo set-default" >&2
  exit 1
fi

echo "publishing ${#assets[@]} archive(s) under $tag on $owner_repo"
# --target names the commit being released. Without it the tag is created at the
# default branch, which is a later engine than the one this branch patches, and
# a `ref:` naming the tag then checks that branch out instead.
gh release view "$tag" --repo "$owner_repo" >/dev/null 2>&1 ||
  gh release create "$tag" --repo "$owner_repo" --title "$tag" \
    --target "$(git rev-parse HEAD)" \
    --notes "Patched build of $version: see patches/mln-rs."
gh release upload "$tag" "${assets[@]}" --repo "$owner_repo" --clobber

git add -f bindings/dart/hook/native_release.json bindings/dart/pubspec.yaml
git commit -m "release: pin $version for $tag"
if ((push)); then
  git push -u origin HEAD
else
  echo "committed the pin; push it when ready"
fi


branch="$(git rev-parse --abbrev-ref HEAD)"
cat <<EOF

Name it in the app's root pubspec.yaml:

  dependencies:
    maplibre_native_ffi:
      git:
        url: https://github.com/$owner_repo
        ref: $branch
        path: bindings/dart
  hooks:
    user_defines:
      maplibre_native_ffi:
        release_url: https://github.com/$owner_repo/releases/download

then check the app took it, rather than a published release:

  flutter pub deps --style=compact | grep maplibre_native_ffi
EOF
