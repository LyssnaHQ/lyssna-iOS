#!/usr/bin/env python3
"""Package the Lyssna dylib into a local Spotify IPA."""

import os
import pathlib
import plistlib
import subprocess
import sys
import tempfile
import zipfile


def spotify_bundle(archive):
    bundles = [
        name for name in archive.namelist()
        if name.startswith("Payload/") and name.count("/") == 2 and name.endswith(".app/Info.plist")
    ]
    if len(bundles) != 1:
        raise ValueError("Expected a single app bundle in the IPA.")
    info = plistlib.loads(archive.read(bundles[0]))
    if (
        info.get("CFBundleIdentifier") != "com.spotify.client"
        or info.get("CFBundleShortVersionString") != "9.2.2"
        or info.get("CFBundleVersion") != "920202587"
        or info.get("CFBundleExecutable") != "Spotify"
    ):
        raise ValueError("Expected Spotify 9.2.2 build 920202587.")
    return bundles[0].removesuffix("/Info.plist"), info


def main():
    source_arg, destination_arg, library, cyan, minimum_ios = sys.argv[1:]
    if not source_arg:
        raise ValueError("Set SPOTIFY_IPA to your decrypted Spotify 9.2.2 IPA.")
    source = pathlib.Path(source_arg).expanduser().resolve()
    output = pathlib.Path(destination_arg).expanduser().absolute()
    if output.resolve() == source or output.suffix.lower() != ".ipa":
        raise ValueError("Set IPA_OUTPUT to a different .ipa file from SPOTIFY_IPA.")
    with zipfile.ZipFile(source) as archive:
        spotify_bundle(archive)

    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".lyssna-", dir=output.parent) as directory:
        candidate = pathlib.Path(directory) / output.name
        subprocess.run(
            [cyan, "-i", str(source), "-o", str(candidate), "-f", library,
             "-n", "Lyssna", "-m", minimum_ios, "-g"],
            check=True,
        )
        with zipfile.ZipFile(candidate) as archive:
            bundle, info = spotify_bundle(archive)
            archive.getinfo(f"{bundle}/Frameworks/Lyssna.dylib")
            if info.get("MinimumOSVersion") != minimum_ios or info.get("UIDeviceFamily") != [1, 2]:
                raise ValueError("Expected a universal iPhone and iPad package.")
        os.replace(candidate, output)
        print(f"Lyssna IPA: {output}")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, KeyError, zipfile.BadZipFile, plistlib.InvalidFileException,
            subprocess.CalledProcessError) as error:
        sys.exit(f"Lyssna IPA: {error}")
