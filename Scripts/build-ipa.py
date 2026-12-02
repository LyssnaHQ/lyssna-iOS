#!/usr/bin/env python3
"""Build a versioned Lyssna IPA for a local sideloading installer."""

import contextlib
import copy
import fcntl
import hashlib
import os
import pathlib
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile

from app_icon import prepare_app_icon

SPOTIFY_VERSION = "9.2.2"
SPOTIFY_BUILD = "920202587"
FIRST_BUILD = (0, 1, 0)
PACKAGE_NAME = re.compile(r"Lyssna-(\d+)\.(\d+)\.(\d+)-([0-9.]+)\.ipa", re.ASCII)


def app_info(archive):
    bundles = [
        name for name in archive.namelist()
        if name.startswith("Payload/") and name.count("/") == 2 and name.endswith(".app/Info.plist")
    ]
    if len(bundles) != 1:
        raise ValueError("Expected a single main app in the IPA.")
    info = plistlib.loads(archive.read(bundles[0]))
    if info.get("CFBundleIdentifier") != "com.spotify.client" or info.get("CFBundleExecutable") != "Spotify":
        raise ValueError("Expected the Spotify app bundle.")
    return bundles[0].removesuffix("/Info.plist"), info


def validate_input(archive):
    bundle, info = app_info(archive)
    if (info.get("CFBundleShortVersionString"), str(info.get("CFBundleVersion"))) != (SPOTIFY_VERSION, SPOTIFY_BUILD):
        raise ValueError(f"Expected original Spotify {SPOTIFY_VERSION} build {SPOTIFY_BUILD}.")
    if "LyssnaSpotifyVersion" in info or f"{bundle}/Frameworks/Lyssna.dylib" in archive.namelist():
        raise ValueError("Use an unmodified Spotify IPA.")
    return bundle


def is_bundle_info(filename, app):
    path = pathlib.PurePosixPath(filename)
    return (
        filename.startswith(f"{app}/")
        and path.name == "Info.plist"
        and path.parent.suffix in {".app", ".appex"}
        and "Frameworks" not in path.parts
    )


def public_version(info):
    version = info.get("CFBundleShortVersionString")
    if not isinstance(version, str) or version != str(info.get("CFBundleVersion")):
        return None
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        return None
    return tuple(map(int, version.split(".")))


def local_lyssna_build(path):
    if path.is_symlink() or not path.is_file():
        return None
    try:
        with zipfile.ZipFile(path) as archive:
            _, info = app_info(archive)
        if info.get("LyssnaSpotifyVersion") and info.get("LyssnaSpotifyBundleVersion"):
            return public_version(info)
    except (ValueError, OSError, KeyError, zipfile.BadZipFile, plistlib.InvalidFileException):
        pass
    return None


def previous_builds(directory, custom_output=None):
    known = {}
    for path in directory.iterdir():
        match = PACKAGE_NAME.fullmatch(path.name)
        if not match and path != custom_output:
            continue
        version = local_lyssna_build(path)
        if version and (not match or version == tuple(map(int, match.groups()[:3]))):
            known[path] = version
    return known


def version_text(version):
    return ".".join(map(str, version))


def destination(setting):
    path = pathlib.Path(setting or "Build").expanduser()
    if path.suffix.lower() == ".ipa":
        return path.parent.resolve(), path.parent.resolve() / path.name
    return path.resolve(), None


@contextlib.contextmanager
def lock_output(directory):
    # One version allocation at a time across local checkouts using this destination.
    digest = hashlib.sha256(os.fsencode(directory)).hexdigest()
    path = pathlib.Path(tempfile.gettempdir()) / f"lyssna-ipa-{digest}.lock"
    with path.open("a") as lock:
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
        yield


def stamp_archive(staged, packaged, bundle, version, work, minimum_ios):
    expected = {}
    with zipfile.ZipFile(staged) as source, zipfile.ZipFile(packaged, "w") as target:
        icon_metadata, icon_files = prepare_app_icon(source, bundle, work, minimum_ios)
        for entry in source.infolist():
            metadata = copy.copy(entry)
            if is_bundle_info(entry.filename, bundle):
                info = plistlib.loads(source.read(entry))
                spotify_version = info["CFBundleShortVersionString"]
                spotify_build = str(info["CFBundleVersion"])
                info.update(
                    CFBundleShortVersionString=version,
                    CFBundleVersion=version,
                    LyssnaSpotifyVersion=spotify_version,
                    LyssnaSpotifyBundleVersion=spotify_build,
                )
                if entry.filename == f"{bundle}/Info.plist":
                    info.pop("CFBundleIconName", None)
                    info.pop("CFBundleAlternateIcons", None)
                    info.update(icon_metadata)
                expected[entry.filename] = (spotify_version, spotify_build)
                target.writestr(metadata, plistlib.dumps(info, fmt=plistlib.FMT_BINARY, sort_keys=False), compress_type=zipfile.ZIP_DEFLATED)
            else:
                if not entry.is_dir():
                    metadata.compress_type = zipfile.ZIP_DEFLATED
                replacement = icon_files.get(entry.filename)
                contents = replacement.open("rb") if replacement else source.open(entry)
                with contents, target.open(metadata, "w") as output:
                    shutil.copyfileobj(contents, output, length=1024 * 1024)
        for name in sorted(icon_files.keys() - set(source.namelist())):
            target.write(icon_files[name], name, compress_type=zipfile.ZIP_DEFLATED)
    return expected, icon_metadata, icon_files


def validate_output(packaged, library, minimum_ios, version, expected, icon_metadata, icon_files):
    with zipfile.ZipFile(packaged) as archive:
        bundle, info = app_info(archive)
        if info.get("MinimumOSVersion") != minimum_ios or info.get("UIDeviceFamily") != [1, 2]:
            raise ValueError("Expected a universal iPhone and iPad package.")
        watch_roots = tuple(f"{bundle}/{name}" for name in ("Watch", "WatchKit", "com.apple.WatchPlaceholder"))
        if any(name.rstrip("/") in watch_roots or name.startswith(tuple(f"{root}/" for root in watch_roots))
               for name in archive.namelist()):
            raise ValueError("The Spotify Watch companion still exists in the IPA.")
        if any(info.get(key) != value for key, value in icon_metadata.items()):
            raise ValueError("Lyssna icon declarations did not verify.")
        for name, path in icon_files.items():
            with archive.open(name) as entry, path.open("rb") as branded:
                if hashlib.file_digest(entry, "sha256").digest() != hashlib.file_digest(branded, "sha256").digest():
                    raise ValueError(f"The packaged Lyssna icon resource did not verify: {name}.")
        if expected.get(f"{bundle}/Info.plist") != (SPOTIFY_VERSION, SPOTIFY_BUILD):
            raise ValueError("Expected the original Spotify version and build.")
        for name, spotify in expected.items():
            info = plistlib.loads(archive.read(name))
            if (
                info.get("CFBundleShortVersionString"), info.get("CFBundleVersion"),
                info.get("LyssnaSpotifyVersion"), info.get("LyssnaSpotifyBundleVersion"),
            ) != (version, version, *spotify):
                raise ValueError(f"Version metadata did not verify for {name}.")
        with archive.open(f"{bundle}/Frameworks/Lyssna.dylib") as embedded, pathlib.Path(library).open("rb") as built:
            if hashlib.file_digest(embedded, "sha256").digest() != hashlib.file_digest(built, "sha256").digest():
                raise ValueError("The packaged Lyssna dylib differs from the build.")


def build(source, output, library, cyan, minimum_ios, bundle, version):
    with tempfile.TemporaryDirectory(prefix="lyssna-ipa-") as directory:
        work = pathlib.Path(directory)
        staged = work / "injected.ipa"
        packaged = work / "completed.ipa"
        subprocess.run(
            [cyan, "-i", str(source), "-o", str(staged), "-f", library,
             "-n", "Lyssna", "-m", minimum_ios, "--no-watch", "-g", "-c", "0"],
            check=True,
        )
        verified_inputs = stamp_archive(staged, packaged, bundle, version, work, minimum_ios)
        validate_output(packaged, library, minimum_ios, version, *verified_inputs)
        print("Verified the Lyssna icons and removal of the Watch companion.", flush=True)
        # Keep intermediates off shared storage. The destination only sees
        # the new IPA name once the validated archive has been copied.
        descriptor, temporary = tempfile.mkstemp(prefix=".lyssna-", suffix=".partial", dir=output.parent)
        try:
            with os.fdopen(descriptor, "wb") as target, packaged.open("rb") as ready:
                shutil.copyfileobj(ready, target, length=1024 * 1024)
                target.flush()
                os.fsync(target.fileno())
            os.replace(temporary, output)
        finally:
            pathlib.Path(temporary).unlink(missing_ok=True)


def main():
    source_arg, output_arg, library, cyan, minimum_ios = sys.argv[1:]
    if not source_arg:
        raise ValueError(f"Set SPOTIFY_IPA to your decrypted Spotify {SPOTIFY_VERSION} IPA.")
    source = pathlib.Path(source_arg).expanduser().resolve()
    with zipfile.ZipFile(source) as archive:
        bundle = validate_input(archive)

    directory, custom_output = destination(output_arg)
    directory.mkdir(parents=True, exist_ok=True)
    with lock_output(directory):
        previous = previous_builds(directory, custom_output)
        latest = max(previous.values(), default=None)
        version = FIRST_BUILD if latest is None else (latest[0], latest[1], latest[2] + 1)
        version_string = version_text(version)
        output = custom_output or (directory / f"Lyssna-{version_string}-{SPOTIFY_VERSION}.ipa")
        if output.resolve() == source or output.is_symlink():
            raise ValueError("Choose an output distinct from the source IPA and any symlink.")
        match = PACKAGE_NAME.fullmatch(output.name)
        if match and output.name != f"Lyssna-{version_string}-{SPOTIFY_VERSION}.ipa":
            raise ValueError(f"The next package is Lyssna-{version_string}-{SPOTIFY_VERSION}.ipa.")
        if output.exists() and output not in previous:
            raise ValueError(f"Refusing to replace an unrelated IPA at {output}.")

        print(f"Lyssna {version_string} for Spotify {SPOTIFY_VERSION}", flush=True)
        build(source, output, library, cyan, minimum_ios, bundle, version_string)
        print(f"Lyssna IPA: {output}", flush=True)
        for path in previous:
            if path != output:
                try:
                    path.unlink(missing_ok=True)
                except OSError as error:
                    print(f"Could not remove older Lyssna IPA {path.name}: {error}", file=sys.stderr)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, KeyError, zipfile.BadZipFile, plistlib.InvalidFileException,
            subprocess.CalledProcessError) as error:
        sys.exit(f"Lyssna IPA: {error}")
