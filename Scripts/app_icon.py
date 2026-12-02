"""Build Lyssna's catalog and loose app icons for the device IPA."""

from collections import Counter
import hashlib
import json
from pathlib import Path
import shutil
import subprocess


ASSETS = Path(__file__).resolve().parent.parent / "Assets"
CATALOG_NAME = "Assets.car"


def rendition_inventory(catalog):
    entries = json.loads(subprocess.check_output(["/usr/bin/assetutil", "--info", str(catalog)]))
    icons, other = Counter(), Counter()
    for entry in entries:
        name = entry.get("Name")
        asset_type = entry.get("AssetType")
        is_icon = (name, asset_type) in {("AppIcon", "Icon Image"), ("AppIcon_Assets/Logo", "Vector")}
        inventory = icons if is_icon else other
        rendition = tuple(entry.get(key) for key in ("Name", "AssetType", "Appearance", "Idiom", "Scale", "SHA1Digest"))
        if rendition[-1] is not None:
            inventory[rendition] += 1
    return icons, other


def compile_catalog(archive, bundle, work, minimum_ios):
    catalog = work / CATALOG_NAME
    with archive.open(f"{bundle}/{CATALOG_NAME}") as source, catalog.open("wb") as target:
        shutil.copyfileobj(source, target)
    original_icon, original_assets = rendition_inventory(catalog)

    compiled = work / "compiled-icon"
    compiled.mkdir()
    subprocess.run(
        ["/usr/bin/xcrun", "--sdk", "iphoneos", "actool", str(ASSETS / "AppIcon.icon"),
         "--compile", str(compiled), "--app-icon", "AppIcon", "--platform", "iphoneos",
         "--target-device", "iphone", "--target-device", "ipad",
         "--minimum-deployment-target", minimum_ios, "--output-partial-info-plist", str(work / "IconInfo.plist")],
        check=True, stdout=subprocess.DEVNULL,
    )
    compiled_catalog = compiled / CATALOG_NAME
    expected_icon, _ = rendition_inventory(compiled_catalog)
    if sum(original_icon.values()) == 7 and not (original_icon - expected_icon):
        subprocess.run(["/usr/bin/assetutil", "--validate-file", str(catalog)], check=True, stdout=subprocess.DEVNULL)
        return catalog

    patcher = work / "replace-app-icon"
    subprocess.run(
        ["/usr/bin/xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-Wall", "-Wextra", "-framework", "Foundation",
         str(Path(__file__).with_name("replace-app-icon.m")), "-o", str(patcher)],
        check=True,
    )
    subprocess.run([str(patcher), str(compiled_catalog), str(catalog)], check=True)
    subprocess.run(["/usr/bin/assetutil", "--validate-file", str(catalog)], check=True, stdout=subprocess.DEVNULL)
    branded_icon, branded_assets = rendition_inventory(catalog)
    if sum(branded_icon.values()) != 7 or branded_icon - expected_icon or branded_assets != original_assets:
        raise ValueError("Lyssna icon renditions or Spotify asset catalog did not verify.")
    return catalog


def prepare_app_icon(archive, bundle, work, minimum_ios):
    flat_icon = ASSETS / "LyssnaIcon.png"
    stem = "LyssnaIcon-" + hashlib.sha256(flat_icon.read_bytes()).hexdigest()[:12] + "-"
    names = {
        "AppIcon60x60@2x.png": 120,
        "AppIcon60x60@3x.png": 180,
        "AppIcon76x76@2x~ipad.png": 152,
        "AppIcon83.5x83.5@2x~ipad.png": 167,
        f"{stem}60x60@2x.png": 120,
        f"{stem}60x60@3x.png": 180,
        f"{stem}76x76@2x~ipad.png": 152,
        f"{stem}83.5x83.5@2x~ipad.png": 167,
    }
    images = {}
    for pixels in sorted(set(names.values())):
        image = work / f"icon-{pixels}.png"
        subprocess.run(
            ["/usr/bin/sips", "-z", str(pixels), str(pixels), str(flat_icon), "--out", str(image)],
            check=True, stdout=subprocess.DEVNULL,
        )
        images[pixels] = image
    files = {name: images[pixels] for name, pixels in names.items()}
    files["AppIcon.png"] = flat_icon
    files[CATALOG_NAME] = compile_catalog(archive, bundle, work, minimum_ios)

    phone = [f"{stem}60x60"]
    tablet = [*phone, f"{stem}76x76", f"{stem}83.5x83.5"]
    metadata = {"CFBundleIconFile": "AppIcon.png", "CFBundleIconFiles": tablet}
    for key, icon_files in (("CFBundleIcons", phone), ("CFBundleIcons~ipad", tablet)):
        metadata[key] = {"CFBundlePrimaryIcon": {"CFBundleIconName": "AppIcon", "CFBundleIconFiles": icon_files}}
    return metadata, {f"{bundle}/{name}": path for name, path in files.items()}
