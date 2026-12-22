#!/usr/bin/env python3
"""Pins a patched build of maplibre-native-ffi, so an app can name it by git URL.

Run this at the root of a `maplibre-native-ffi` checkout whose
`third_party/mln-rs` carries the patches of `patches/mln-rs`. It packages one
archive per preset, hashes what it packaged, and writes the artifact pin that
`bindings/dart/hook/build.dart` reads: from a checkout that pin is missing,
because the release workflow writes it and git ignores it, and without it the
hook refuses with "Only a published maplibre_native_ffi package downloads the
native library". It also stamps the package version, which a checkout leaves at
0.0.0 and which has to equal the one an app's `maplibre_native` pins.

The pin it writes mirrors the artifact index of a release
(`tools/release/native_package_release.py`: `artifact_index`), minus the SBOM
reference, which the hook does not read. A native platform's one archive
carries all of its backends, and the hook picks it by platform alone, so each
platform appears once.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import re
import subprocess
import sys
import tarfile

DESCRIPTOR = "share/maplibre-native-c/artifact.json"
DIST = pathlib.Path("build/packages/native/dist")
PIN = pathlib.Path("bindings/dart/hook/native_release.json")
PUBSPEC = pathlib.Path("bindings/dart/pubspec.yaml")
HOOK = pathlib.Path("bindings/dart/hook/build.dart")
VERSION = re.compile(r"(?:0|[1-9][0-9]*)\.[0-9]{4}(?:0[1-9]|1[0-2])\.(?:0|[1-9][0-9]*)")


def fail(message: str) -> None:
    raise SystemExit(f"error: {message}")


def run(command: list[str]) -> None:
    print("+ " + " ".join(command), flush=True)
    try:
        subprocess.run(command, check=True)
    except FileNotFoundError:
        fail(f"{command[0]} is not on PATH; install it with `mise install` first")
    except subprocess.CalledProcessError as error:
        fail(
            f"`{' '.join(command)}` failed with exit status {error.returncode}; "
            "the messages above it say why"
        )


def sha256(path: pathlib.Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as file:
        for chunk in iter(lambda: file.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def install_descriptor(root: pathlib.Path, preset: str) -> pathlib.Path:
    return root / "build" / preset / "install" / DESCRIPTOR


def archive_descriptor(archive: pathlib.Path) -> dict:
    """The artifact descriptor an archive holds, which describes what it serves."""
    with tarfile.open(archive) as tar:
        members = tar.getmembers()
        roots = {member.name.split("/", 1)[0] for member in members}
        if roots != {archive.name.removesuffix(".tar.gz")}:
            fail(
                f"{archive.name} holds {sorted(roots)} at its top level; "
                "the hook renames its one root after the archive"
            )
        found = [
            member
            for member in members
            if member.isfile() and member.name.endswith(DESCRIPTOR)
        ]
        if len(found) != 1:
            fail(f"{archive} holds {len(found)} {DESCRIPTOR}; expected one")
        content = tar.extractfile(found[0]).read()
    return json.loads(content)


def package(
    root: pathlib.Path, preset: str, *, build: bool, archive: bool
) -> tuple[pathlib.Path, dict]:
    """Builds and packages `preset`, and describes the archive it produced."""
    descriptor = install_descriptor(root, preset)
    if build and not descriptor.exists():
        run(["mise", "run", "build", preset])
    if not descriptor.exists():
        fail(f"{preset} has no {DESCRIPTOR}; build it with `mise run build {preset}`")
    name = json.loads(descriptor.read_text(encoding="utf-8"))["name"]
    built = root / DIST / f"maplibre-native-c-{name}.tar.gz"
    if archive and not built.exists():
        run(["mise", "run", "archive-native", preset])
    if not built.exists():
        fail(
            f"{preset} has no {built.relative_to(root)}; "
            f"package it with `mise run archive-native {preset}`"
        )
    described = archive_descriptor(built)
    if described["name"] != name:
        fail(f"{built.name} holds {described['name']}, not {name}")
    return built, described


def index(tag: str, packaged: list[tuple[pathlib.Path, dict]]) -> dict:
    """The pin of `tag`: what a release index holds, and the hook reads."""
    release = None
    platforms: dict[str, dict] = {}
    artifacts: list[dict] = []
    for archive, described in packaged:
        identity = {
            "schemaVersion": described["schemaVersion"],
            "tag": tag,
            "version": described["version"],
            "commit": described["commit"],
        }
        if release is None:
            release = identity
        elif identity != release:
            fail(f"{archive.name} is from another build than the rest")
        platform = described["platform"]
        if platforms.setdefault(platform["id"], platform) != platform:
            fail(f"{archive.name} describes {platform['id']} unlike another archive")
        # A native platform's one archive carries all of its backends, and the
        # hook picks it by platform alone, so a second one is unaddressable.
        if any(artifact["platform"] == platform["id"] for artifact in artifacts):
            fail(f"{archive.name} is another archive of {platform['id']}")
        backends = described["backends"]
        if platform["defaultBackend"] not in backends:
            fail(
                f"{archive.name} carries {backends}, not {platform['id']}'s "
                f"default backend {platform['defaultBackend']}"
            )
        artifacts.append(
            {
                "platform": platform["id"],
                "backends": backends,
                "archive": archive.name,
                "sha256": sha256(archive),
            }
        )
    if release is None:
        fail("a pin needs at least one archive")
    return release | {
        "platforms": [platforms[name] for name in sorted(platforms)],
        "artifacts": sorted(artifacts, key=lambda artifact: artifact["archive"]),
    }


def stamp(root: pathlib.Path, version: str) -> pathlib.Path:
    """Sets the package version, which a checkout leaves at 0.0.0."""
    pubspec = root / PUBSPEC
    text, count = re.subn(
        r"^version: .*$",
        f"version: {version}",
        pubspec.read_text(encoding="utf-8"),
        flags=re.MULTILINE,
    )
    if count != 1:
        fail(f"{pubspec} has {count} version fields; expected one")
    pubspec.write_text(text, encoding="utf-8")
    return pubspec


def next_steps(tag: str, version: str, pin: dict, presets: list[str]) -> str:
    archives = " ".join(
        f"build/packages/native/dist/{entry['archive']}" for entry in pin["artifacts"]
    )
    release = (
        f'gh release create {tag} --title "{tag}" --target "$(git rev-parse HEAD)" '
        f'--notes "Patched build of {version}: see patches/mln-rs." {archives}'
    )
    return f"""
Now publish the archives and commit the pin, on this checkout:

  {release}
  git add -f {PIN} {PUBSPEC}
  git commit -m "release: pin {version} for {tag}"
  git push origin HEAD

and name the release's host in the app, which verified the pin against it:

  hooks:
    user_defines:
      maplibre_native_ffi:
        release_url: https://github.com/OWNER/maplibre-native-ffi/releases/download

Presets packaged: {", ".join(presets)}
"""


def main(arguments: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("presets", nargs="+", help="CMake presets to package")
    parser.add_argument(
        "--tag", required=True, help="the release tag these archives publish under"
    )
    parser.add_argument(
        "--version",
        default="0.202612.5",
        help="the version the package reports, which the app's maplibre_native pins",
    )
    parser.add_argument("--root", type=pathlib.Path, default=pathlib.Path("."))
    parser.add_argument(
        "--skip-build", action="store_true", help="package what is already built"
    )
    parser.add_argument(
        "--skip-archive",
        action="store_true",
        help="reuse the archives already packaged",
    )
    parser.add_argument(
        "--dry-run", action="store_true", help="print the pin instead of writing it"
    )
    args = parser.parse_args(arguments)

    root = args.root.resolve()
    for anchor in (HOOK, PUBSPEC):
        if not (root / anchor).exists():
            fail(f"{root} is not a maplibre-native-ffi checkout: no {anchor}")
    if VERSION.fullmatch(args.version) is None:
        fail(
            f"{args.version} is not a version an app can require; "
            "expected API_EPOCH.YYYYMM.REVISION"
        )

    packaged = [
        package(
            root,
            preset,
            build=not args.skip_build,
            archive=not args.skip_archive,
        )
        for preset in args.presets
    ]
    pin = index(args.tag, packaged)
    content = json.dumps(pin, indent=2) + "\n"
    if args.dry_run:
        sys.stdout.write(content)
        return 0

    written = root / PIN
    written.parent.mkdir(parents=True, exist_ok=True)
    written.write_text(content, encoding="utf-8")
    stamped = stamp(root, args.version)
    print(f"wrote {PIN} and stamped {stamped} with version: {args.version}")
    sys.stdout.write(next_steps(args.tag, args.version, pin, args.presets))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
