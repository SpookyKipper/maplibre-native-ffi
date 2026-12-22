# Serving a patched build to an app, from a git URL

An app cannot name a patched library by git alone:
`hooks.user_defines.maplibre_native_ffi.local_build` takes a filesystem path,
and a git checkout of this package carries neither the native library nor the
pin that says where it comes from. This branch carries the engine patches in
`patches/mln-rs/`, which the `deps.submodules` provider applies to the
`third_party/mln-rs` worktree the native build compiles, and `release.sh` turns
a build of it into what an app can consume:

- `build/packages/native/dist/*.tar.gz`, uploaded as assets of a release here;
- `bindings/dart/hook/native_release.json`, the pin naming that release and the
  digest of each archive. It is ignored by `bindings/dart/.gitignore`, so it is
  committed with `git add -f`, and without it the hook refuses every build;
- `bindings/dart/pubspec.yaml` with the version the app requires, where a
  checkout says `0.0.0` and the app pins the package exactly.

## One command

On a machine with the toolchain (a build of this repository needs CMake, Cargo
and the platform SDK bits `mise install` fetches; an Android build also needs
the SDK/NDK that `mise -E android install` and `mise run android-sdk-packages`
install):

```bash
tools/fork-release/release.sh --tag patched-202612.5 --version 0.202612.5 \
  android-arm64
```

It checks the patches are on the submodule worktree, builds and packages each
preset that is not built yet (`mise run build`, `mise run archive-native`),
writes the pin, stamps the version, publishes the archives as the release
`patched-202612.5`, commits the pin, pushes, and prints the stanza below with
this repository's name in it.

`--no-push` commits the pin without pushing. Presets are the CMake presets of
this repository: `android-arm64`, `ios-arm64`, `macos-arm64`, `linux-gnu-x64`, …
One archive per platform is enough for an app that builds for one: a platform's
archive carries every backend it was configured with (`vulkan;opengl` on
Android, `metal` on Apple platforms), and the pin records which of them the
platform defaults to. The two defines an app sets are `release_url` here and
`local_build` for a build on its own disk; the backend is chosen at runtime, not
in the pubspec.

## Without the GitHub CLI

Git cannot attach a file to a release: a release and its assets live in the API,
not in a ref. The hook does not need one, though — it only fetches
`<release_url>/<tag>/<archive>` over HTTP and checks the digest — so the
archives can live in a branch and be served by the raw host instead.
`--assets-branch` commits them there, one directory per tag, and makes no
release call at all:

```bash
tools/fork-release/release.sh --tag patched-202612.5 --version 0.202612.5 \
  --assets-branch assets android-arm64
```

It needs `git`, `mise` and `python3`, no token, and it builds the assets commit
with plumbing, so the checkout, its index, and uncommitted work are untouched.
The pin is written exactly as in the release mode: the digest is of the
archive's bytes, so the download is verified the same way. In the app,
`release_url` becomes the branch's raw host:

```yaml
release_url: https://raw.githubusercontent.com/OWNER/maplibre-native-ffi/refs/heads/assets
```

A later tag adds a directory beside the earlier ones rather than replacing them,
so a pin that names the old tag keeps working. Uploading an asset in the web UI
reaches the same hook through `releases/download`; this mode is for a machine
that would rather not hold a token at all.

## In the app

```yaml
dependencies:
  maplibre_native_ffi:
    git:
      url: https://github.com/OWNER/maplibre-native-ffi
      ref: patched-202612.5
      path: bindings/dart
hooks:
  user_defines:
    maplibre_native_ffi:
      release_url: https://github.com/OWNER/maplibre-native-ffi/releases/download
```

`ref` picks the pin and the version pub needs; `release_url` sends the download
to this fork's release instead of `maplibre/maplibre-native-ffi`, whose tag has
no such assets. Check that the app took it:

```bash
flutter pub deps --style=compact | grep maplibre_native_ffi
```

A build for a platform the pin has no archive for fails with
`publishes no archives for <platform>; expected one`; package that preset under
a new tag rather than renaming an asset of an existing one.

## Why the version is the engine's, not the tag's

`maplibre_native` depends on `maplibre_native_ffi` at an exact version —
`0.202612.5` for `maplibre` 0.5.0 — so the package a git dependency reports has
to be that exact version. The tag names the release here and stays free, which
is why the pin is written by `write_pin.py` and not by
`tools/release/dart_release.py`: that one derives the version from the tag.

## The tag has to name this commit

`gh release create` without `--target` creates the tag at the repository's
default branch, which carries a later engine than the one this branch patches. A
`ref:` naming that tag then checks the default branch out, and the app fails
with a missing pin rather than a version mismatch. `release.sh` passes
`--target "$(git rev-parse HEAD)"` so the tag names the released commit; a tag
made by hand needs the same care, and a tag and a branch of one name are
ambiguous to Git, which prefers the tag.

## When the engine moves

The patches are against `third_party/mln-rs` at the commit the release tag pins.
A newer tag pins a newer mln-rs, so the patches may need rebasing; build a new
tag's archives under a new release tag and update `ref` in the app. The pin
names one release, so it serves one engine tag at a time. Delete
`patches/mln-rs/` once a `maplibre_native_ffi` release carries both fixes
upstream.
