# Serving a patched build to an app, from a git URL

An app cannot name a patched library by git alone:
`hooks.user_defines.maplibre_native_ffi.local_build` takes a filesystem path,
and a git checkout of this package carries neither the native library nor the
pin that says where it comes from. This branch carries the engine patch in
`patches/maplibre-native/0087-vector-tile-transition-fades.patch`, which the
`deps.submodules` provider applies with the rest of the patches this repository
carries, and `release.sh` turns a build of it into what an app can consume:

- `build/packages/native/dist/*.tar.gz`, uploaded as assets of a release here;
- `bindings/dart/hook/native_release.json`, the pin naming that release and
  the digest of each archive. It is ignored by `bindings/dart/.gitignore`, so it
  is committed with `git add -f`, and without it the hook refuses every build;
- `bindings/dart/pubspec.yaml` with the version the app requires, where a
  checkout says `0.0.0` and the app pins the package exactly.

## One command

On a machine with the toolchain (a build of this repository needs CMake and the
platform SDK bits `mise install` fetches):

```bash
tools/fork-release/release.sh --tag patched-202611.0 --version 0.202611.0 \
  android-arm64-egl android-arm64-vulkan
```

It checks the patch is on the submodule worktree, builds and packages each
preset that is not built yet (`mise run build`, `mise run archive-native`),
writes the pin, stamps the version, publishes the archives as the release
`patched-202611.0`, commits the pin, pushes, and prints the stanza below with
this repository's name in it.

`--no-push` commits the pin without pushing. Presets are the CMake presets of
this repository: `android-arm64-egl`, `android-arm64-vulkan`,
`ios-arm64-metal`, `ios-simulator-arm64-metal`, `macos-arm64-metal`,
`linux-gnu-x64-vulkan`, … One archive per platform is enough for an app that
builds for one; the pin records each platform's default backend, and an app can
pick another with `hooks.user_defines.maplibre_native_ffi.backend.<os>`.

## In the app

```yaml
dependencies:
  maplibre_native_ffi:
    git:
      url: https://github.com/OWNER/maplibre-native-ffi
      ref: patched-202611.0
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

A build for a platform the pin has no archive for fails with `publishes no
archives for <platform> <backend>; expected one`; package that preset under a
new tag rather than renaming an asset of an existing one.

## Why the version is the engine's, not the tag's

`maplibre_native` depends on `maplibre_native_ffi` at an exact version —
`0.202611.0` for `maplibre` 0.4.1 — so the package a git dependency reports has
to be that exact version. The tag names the release here and stays free, which
is why the pin is written by `write_pin.py` and not by
`tools/release/dart_release.py`: that one derives the version from the tag.

## When the engine moves

The patch is against `third_party/maplibre-native` at the commit the release
tag pins. A newer tag rebuilds the submodule elsewhere, so the patch may need
rebasing; build a new tag's archives under a new release tag and update `ref`
in the app. Carrying both is possible: the pin names one release, so it serves
one engine tag at a time.
