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

from app_icon import ASSETS, prepare_app_icon

SUPPORTED_SPOTIFY = {"9.2.2": "920202587", "9.2.4": "920402656", "9.2.6": "920602785"}
FIRST_BUILD = (0, 1, 0)
PACKAGE_NAME = re.compile(r"Lyssna-(\d+)\.(\d+)\.(\d+)-([0-9.]+)\.ipa", re.ASCII)
WATCH_DIRECTORIES = {"Watch", "WatchKit", "com.apple.WatchPlaceholder"}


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


def validate_input(archive, update):
    bundle, info = app_info(archive)
    contains_lyssna = f"{bundle}/Frameworks/Lyssna.dylib" in archive.namelist()
    if update:
        version = info.get("LyssnaSpotifyVersion")
        build = str(info.get("LyssnaSpotifyBundleVersion"))
        if not contains_lyssna or not public_version(info):
            raise ValueError("Set LYSSNA_BASE_IPA to a prior versioned Lyssna IPA.")
    else:
        version = info.get("CFBundleShortVersionString")
        build = str(info.get("CFBundleVersion"))
        if contains_lyssna or "LyssnaSpotifyVersion" in info:
            raise ValueError("Use a stock Spotify IPA, or set LYSSNA_BASE_IPA to update a Lyssna IPA.")
    if not isinstance(version, str) or SUPPORTED_SPOTIFY.get(version) != build:
        supported = ", ".join(f"{version} build {build}" for version, build in SUPPORTED_SPOTIFY.items())
        raise ValueError(f"Supported Spotify versions: {supported}.")
    return bundle, (version, build), public_version(info) if update else None


def is_bundle_info(filename, app):
    path = pathlib.PurePosixPath(filename)
    return (
        filename.startswith(f"{app}/")
        and path.name == "Info.plist"
        and path.parent.suffix in {".app", ".appex"}
        and "Frameworks" not in path.parts
    )


def is_watch_entry(name, bundle):
    prefix = f"{bundle}/"
    return name.startswith(prefix) and name[len(prefix):].partition("/")[0] in WATCH_DIRECTORIES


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


def prepare_launch_screen(bundle, work, minimum_ios):
    source = ASSETS / "LaunchScreen"
    storyboard = source / "LyssnaLaunchScreen.storyboard"
    artwork = source / "LyssnaLaunchLogo.png"
    digest = hashlib.sha256(storyboard.read_bytes() + artwork.read_bytes()).hexdigest()[:12]
    name = f"LyssnaLaunch-{digest}"
    compiled = work / f"{name}.storyboardc"
    subprocess.run(
        ["/usr/bin/xcrun", "--sdk", "iphoneos", "ibtool", "--errors", "--warnings",
         "--compile", str(compiled), str(storyboard), "--minimum-deployment-target", minimum_ios,
         "--target-device", "iphone", "--target-device", "ipad"],
        check=True,
    )
    files = {f"{bundle}/{artwork.name}": artwork}
    for path in compiled.rglob("*"):
        if not path.is_file():
            continue
        relative = path.relative_to(compiled).as_posix()
        files[f"{bundle}/{name}.storyboardc/{relative}"] = path
        # Spotify can instantiate its original storyboard during startup.
        files[f"{bundle}/LaunchScreen.storyboardc/{relative}"] = path
    if f"{bundle}/{name}.storyboardc/Info.plist" not in files:
        raise ValueError("The Lyssna launch storyboard did not compile.")
    return name, files


def replaced_launch_resource(filename, bundle, files):
    if not filename.startswith(f"{bundle}/"):
        return False
    directory = filename[len(bundle) + 1:].split("/", 1)[0]
    is_launch_storyboard = directory == "LaunchScreen.storyboardc" or (
        directory.startswith("LyssnaLaunch-") and directory.endswith(".storyboardc")
    )
    return is_launch_storyboard and filename not in files


def stamp_archive(staged, packaged, bundle, version, work, minimum_ios, library):
    expected = {}
    with zipfile.ZipFile(staged) as source, zipfile.ZipFile(packaged, "w") as target:
        icon_metadata, files = prepare_app_icon(source, bundle, work, minimum_ios)
        launch_name, launch_files = prepare_launch_screen(bundle, work, minimum_ios)
        files.update(launch_files)
        branding = {**icon_metadata, "UILaunchStoryboardName": launch_name}
        resources = ASSETS / "LyssnaResources"
        files.update({
            f"{bundle}/{path.relative_to(ASSETS).as_posix()}": path
            for path in resources.rglob("*") if path.is_file() and not path.name.startswith(".")
        })
        files[f"{bundle}/Frameworks/Lyssna.dylib"] = pathlib.Path(library)
        files[f"{bundle}/Frameworks/LyssnaAudioCodecs.dylib"] = pathlib.Path(library).with_name("LyssnaAudioCodecs.dylib")
        files[f"{bundle}/LyssnaResources/LyssnaAudioCodecs.txt"] = pathlib.Path(library).with_name("LyssnaAudioCodecs.txt")
        for entry in source.infolist():
            if is_watch_entry(entry.filename, bundle) or replaced_launch_resource(entry.filename, bundle, files):
                continue
            metadata = copy.copy(entry)
            if is_bundle_info(entry.filename, bundle):
                info = plistlib.loads(source.read(entry))
                spotify_version = info.get("LyssnaSpotifyVersion", info["CFBundleShortVersionString"])
                spotify_build = str(info.get("LyssnaSpotifyBundleVersion", info["CFBundleVersion"]))
                info.update(
                    CFBundleShortVersionString=version,
                    CFBundleVersion=version,
                    LyssnaSpotifyVersion=spotify_version,
                    LyssnaSpotifyBundleVersion=spotify_build,
                )
                if entry.filename == f"{bundle}/Info.plist":
                    info.pop("CFBundleIconName", None)
                    info.pop("CFBundleAlternateIcons", None)
                    for key in list(info):
                        if key.split("~", 1)[0] in {"UILaunchScreen", "UILaunchScreens", "UILaunchStoryboards", "UILaunchStoryboardName"}:
                            del info[key]
                    info.update(branding)
                    info.setdefault("NSMotionUsageDescription", "Lyssna uses device motion to move the words in Space Gravity.")
                    info.setdefault("NSMicrophoneUsageDescription", "Lyssna uses your microphone when you speak a request to Spotify DJ.")
                    info.setdefault("NSSpeechRecognitionUsageDescription", "Lyssna transcribes voice requests to Spotify DJ on this device.")
                    info.setdefault("NSLocalNetworkUsageDescription", "Lyssna looks up the model of the AirPlay receiver you selected.")
                    services = info.setdefault("NSBonjourServices", [])
                    if "_airplay._tcp" not in services:
                        services.append("_airplay._tcp")
                expected[entry.filename] = (spotify_version, spotify_build)
                target.writestr(metadata, plistlib.dumps(info, fmt=plistlib.FMT_BINARY, sort_keys=False), compress_type=zipfile.ZIP_DEFLATED)
            else:
                if not entry.is_dir():
                    metadata.compress_type = zipfile.ZIP_DEFLATED
                replacement = files.get(entry.filename)
                contents = replacement.open("rb") if replacement else source.open(entry)
                with contents, target.open(metadata, "w") as output:
                    shutil.copyfileobj(contents, output, length=1024 * 1024)
        for name in sorted(files.keys() - set(source.namelist())):
            target.write(files[name], name, compress_type=zipfile.ZIP_DEFLATED)
    return expected, branding, files


def validate_output(packaged, minimum_ios, version, spotify, expected, branding, files):
    with zipfile.ZipFile(packaged) as archive:
        bundle, info = app_info(archive)
        if info.get("MinimumOSVersion") != minimum_ios or info.get("UIDeviceFamily") != [1, 2]:
            raise ValueError("Expected a universal iPhone and iPad package.")
        if any(is_watch_entry(name, bundle) for name in archive.namelist()):
            raise ValueError("The Spotify Watch companion still exists in the IPA.")
        if any(info.get(key) != value for key, value in branding.items()):
            raise ValueError("Lyssna icon or launch storyboard declarations did not verify.")
        for name, path in files.items():
            with archive.open(name) as entry, path.open("rb") as branded:
                if hashlib.file_digest(entry, "sha256").digest() != hashlib.file_digest(branded, "sha256").digest():
                    raise ValueError(f"The packaged Lyssna resource did not verify: {name}.")
        if expected.get(f"{bundle}/Info.plist") != spotify:
            raise ValueError("Expected the original Spotify version and build.")
        for name, spotify in expected.items():
            info = plistlib.loads(archive.read(name))
            if (
                info.get("CFBundleShortVersionString"), info.get("CFBundleVersion"),
                info.get("LyssnaSpotifyVersion"), info.get("LyssnaSpotifyBundleVersion"),
            ) != (version, version, *spotify):
                raise ValueError(f"Version metadata did not verify for {name}.")


def verify_existing_loader(ipa, bundle, minimum_ios, work):
    executable = work / "Spotify"
    with zipfile.ZipFile(ipa) as archive:
        _, info = app_info(archive)
        if info.get("MinimumOSVersion") != minimum_ios:
            raise ValueError("The previous Lyssna IPA has a different deployment target.")
        with archive.open(f"{bundle}/Spotify") as file, executable.open("wb") as target:
            shutil.copyfileobj(file, target, length=1024 * 1024)
    dependencies = subprocess.check_output(["/usr/bin/otool", "-L", executable], text=True)
    if not re.search(r"^\s*@rpath/Lyssna\.dylib\s", dependencies, re.MULTILINE):
        raise ValueError("The base IPA does not load the Lyssna dylib.")


def build(source, output, library, cyan, minimum_ios, bundle, version, spotify, update):
    with tempfile.TemporaryDirectory(prefix="lyssna-ipa-") as directory:
        work = pathlib.Path(directory)
        packaged = work / "completed.ipa"
        if update:
            verify_existing_loader(source, bundle, minimum_ios, work)
            staged = source
        else:
            staged = work / "injected.ipa"
            subprocess.run(
                [cyan, "-i", str(source), "-o", str(staged), "-f", library,
                 "-n", "Lyssna", "-m", minimum_ios, "--no-watch", "-g", "-c", "0"],
                check=True,
            )
        verified_inputs = stamp_archive(staged, packaged, bundle, version, work, minimum_ios, library)
        validate_output(packaged, minimum_ios, version, spotify, *verified_inputs)
        print("Verified Lyssna resources and removal of the Watch companion.", flush=True)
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
    base_arg = os.environ.get("LYSSNA_BASE_IPA", "")
    if source_arg and base_arg:
        raise ValueError("Set SPOTIFY_IPA or LYSSNA_BASE_IPA.")
    if not source_arg and not base_arg:
        raise ValueError("Set SPOTIFY_IPA to a supported decrypted Spotify IPA.")
    source = pathlib.Path(source_arg or base_arg).expanduser().resolve()
    update = bool(base_arg)
    with zipfile.ZipFile(source) as archive:
        bundle, spotify, base_version = validate_input(archive, update)

    directory, custom_output = destination(output_arg)
    directory.mkdir(parents=True, exist_ok=True)
    with lock_output(directory):
        previous = previous_builds(directory, custom_output)
        latest = max(previous.values(), default=base_version)
        if base_version is not None:
            latest = max(base_version, latest)
        version = FIRST_BUILD if latest is None else (latest[0], latest[1], latest[2] + 1)
        version_string = version_text(version)
        package_name = f"Lyssna-{version_string}-{spotify[0]}.ipa"
        output = custom_output or (directory / package_name)
        if output.resolve() == source or output.is_symlink():
            raise ValueError("Choose an output distinct from the source IPA and any symlink.")
        match = PACKAGE_NAME.fullmatch(output.name)
        if match and output.name != package_name:
            raise ValueError(f"The next package is {package_name}.")
        if output.exists() and output not in previous:
            raise ValueError(f"Refusing to replace an unrelated IPA at {output}.")

        print(f"Lyssna {version_string} for Spotify {spotify[0]}", flush=True)
        build(source, output, library, cyan, minimum_ios, bundle, version_string, spotify, update)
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
