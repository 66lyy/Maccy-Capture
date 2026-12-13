import argparse
import base64
import hashlib
import json
import pathlib
import plistlib
import re
import xml.etree.ElementTree as ET

SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", SPARKLE)


def archive_digest(archive):
    digest = hashlib.sha256()
    with archive.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def validate_metadata(metadata, archive):
    revision = metadata["sourceRevision"]
    version = metadata["version"]
    short_version = metadata["shortVersion"]
    if not re.fullmatch(r"[0-9a-f]{40}", revision):
        raise ValueError("Expected a complete source revision")
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", version):
        raise ValueError("Expected a numeric build version")
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", short_version):
        raise ValueError("Expected a numeric release version")
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", metadata["minimumSystemVersion"]):
        raise ValueError("Expected a numeric minimum system version")
    expected = f"Maccy-Capture-{short_version}-build{version}-{revision[:12]}-universal.zip"
    if metadata["filename"] != expected or archive.name != expected:
        raise ValueError("Archive name does not match the release, build and source revision")
    if type(metadata["length"]) is not int or not 0 < metadata["length"] == archive.stat().st_size:
        raise ValueError("Update archive length mismatch")
    if len(base64.b64decode(metadata["signature"], validate=True)) != 64:
        raise ValueError("Expected an Ed25519 signature")


def create_metadata(archive, app, signature, revision):
    with (app / "Contents" / "Info.plist").open("rb") as source:
        info = plistlib.load(source)
    if info["CFBundleIdentifier"] != "local.maccy.capture":
        raise ValueError("Unexpected application identifier")
    metadata = {
        "version": info["CFBundleVersion"],
        "shortVersion": info["CFBundleShortVersionString"],
        "minimumSystemVersion": info["LSMinimumSystemVersion"],
        "filename": archive.name,
        "length": archive.stat().st_size,
        "signature": signature,
        "sourceRevision": revision,
    }
    validate_metadata(metadata, archive)
    metadata["sha256"] = archive_digest(archive)
    return metadata


def verify_archive(metadata, archive):
    validate_metadata(metadata, archive)
    if archive_digest(archive) != metadata["sha256"]:
        raise ValueError("Update archive checksum mismatch")


def verify_release(archive):
    directory = archive.parent
    metadata_file = directory / "UPDATE-METADATA.json"
    metadata = json.loads(metadata_file.read_text(encoding="utf-8"))
    verify_archive(metadata, archive)
    manifest = (directory / "SHA256SUMS.txt").read_bytes().decode("ascii").removesuffix("\n").split("\n")
    expected = [f"{metadata['sha256']}  {archive.name}"]
    for path in [archive.with_suffix(".dmg"), directory / "BUILD-INFO.txt", metadata_file]:
        expected.append(f"{archive_digest(path)}  {path.name}")
    appcast = directory / "capture-appcast.xml"
    if len(manifest) == len(expected) + 1 and appcast.is_file():
        expected.append(f"{archive_digest(appcast)}  {appcast.name}")
    if sorted(manifest) != sorted(expected):
        raise ValueError("Release checksums are incomplete or inconsistent")
    return "\n".join(manifest)


def create_appcast(metadata, repository, asset_id, archive):
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repository) or asset_id <= 0:
        raise ValueError("Expected a GitHub repository and asset identifier")
    verify_archive(metadata, archive)
    root = ET.Element("rss", {"version": "2.0"})
    channel = ET.SubElement(root, "channel")
    ET.SubElement(channel, "title").text = "Maccy Capture updates"
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = f'Maccy Capture {metadata["shortVersion"]} ({metadata["version"]})'
    for key in ["version", "shortVersion", "minimumSystemVersion"]:
        tag = "shortVersionString" if key == "shortVersion" else key
        ET.SubElement(item, f"{{{SPARKLE}}}{tag}").text = metadata[key]
    ET.SubElement(
        item,
        "enclosure",
        {
            "url": f"https://api.github.com/repos/{repository}/releases/assets/{asset_id}",
            "length": str(metadata["length"]),
            "type": "application/octet-stream",
            f"{{{SPARKLE}}}edSignature": metadata["signature"],
            f"{{{SPARKLE}}}installationType": "application",
        },
    )
    return ET.tostring(root, encoding="utf-8", xml_declaration=True)


def main():
    parser = argparse.ArgumentParser()
    subparsers = parser.add_subparsers(dest="command", required=True)
    metadata = subparsers.add_parser("metadata")
    metadata.add_argument("--archive", type=pathlib.Path, required=True)
    metadata.add_argument("--app", type=pathlib.Path, required=True)
    metadata.add_argument("--signature", required=True)
    metadata.add_argument("--revision", required=True)
    metadata.add_argument("--output", type=pathlib.Path, required=True)
    verify = subparsers.add_parser("verify")
    verify.add_argument("--archive", type=pathlib.Path, required=True)
    verify.add_argument("--print-checksums", action="store_true")
    appcast = subparsers.add_parser("appcast")
    appcast.add_argument("--metadata", type=pathlib.Path, required=True)
    appcast.add_argument("--repository", required=True)
    appcast.add_argument("--asset-id", type=int, required=True)
    appcast.add_argument("--archive", type=pathlib.Path, required=True)
    appcast.add_argument("--output", type=pathlib.Path, required=True)
    arguments = parser.parse_args()
    if arguments.command == "metadata":
        result = create_metadata(arguments.archive, arguments.app, arguments.signature, arguments.revision)
        arguments.output.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    elif arguments.command == "verify":
        try:
            checksums = verify_release(arguments.archive)
        except (KeyError, OSError, TypeError, ValueError) as error:
            parser.error(f"Could not verify release: {error}")
        if arguments.print_checksums:
            print(checksums)
    else:
        result = create_appcast(
            json.loads(arguments.metadata.read_text(encoding="utf-8")),
            arguments.repository,
            arguments.asset_id,
            arguments.archive,
        )
        arguments.output.write_bytes(result)


if __name__ == "__main__":
    main()
