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
version="0.202611.0"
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

# The patches under patches/maplibre-native apply to the submodule worktree as a
# dependency pass, and the submodule keeps pointing at maplibre/maplibre-native,
# so a build without one is a build of the engine unpatched.
echo "checking that patches/maplibre-native/0087-vector-tile-transition-fades.patch is applied"
if git -C third_party/maplibre-native diff --quiet HEAD -- src/mln/renderer/tile_pyramid.cpp; then
  echo "syncing the submodule worktree, which applies patches/maplibre-native"
  mise install
  if git -C third_party/maplibre-native diff --quiet HEAD -- src/mln/renderer/tile_pyramid.cpp; then
    echo "error: the patch is not on third_party/maplibre-native; run mise install, then retry" >&2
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

echo "publishing ${#assets[@]} archive(s) under $tag"
gh release view "$tag" >/dev/null 2>&1 ||
  gh release create "$tag" --title "$tag" \
    --notes "Patched build of $version: see patches/maplibre-native/0087-vector-tile-transition-fades.patch."
gh release upload "$tag" "${assets[@]}" --clobber

git add -f bindings/dart/hook/native_release.json bindings/dart/pubspec.yaml
git commit -m "release: pin $version for $tag"
if ((push)); then
  git push -u origin HEAD
else
  echo "committed the pin; push it when ready"
fi

owner_repo="$(gh repo view --json nameWithOwner -q .nameWithOwner)"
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
