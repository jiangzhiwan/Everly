#!/usr/bin/env python3
"""Run a native picker test on a booted simulator using disposable Files fixtures."""

import argparse
import base64
from contextlib import ExitStack
import json
from pathlib import Path
import plistlib
import struct
import subprocess
import tempfile
import zlib


def local_files_directory(simulator):
    data_root = Path(subprocess.check_output(
        ["xcrun", "simctl", "getenv", simulator, "SIMULATOR_SHARED_RESOURCES_DIRECTORY"],
        text=True,
    ).strip())
    app_groups = data_root / "Containers" / "Shared" / "AppGroup"
    for metadata in app_groups.glob("*/.com.apple.mobile_container_manager.metadata.plist"):
        with metadata.open("rb") as stream:
            identifier = plistlib.load(stream).get("MCMMetadataIdentifier")
        storage = metadata.parent / "File Provider Storage"
        if identifier == "group.com.apple.FileProvider.LocalStorage" and storage.is_dir():
            return storage
    raise SystemExit("The simulator's local Files location is unavailable. Launch Files before running this check.")


def card_json(name):
    return json.dumps({
        "spec": "chara_card_v2",
        "spec_version": "2.0",
        "data": {
            "name": name,
            "description": "An adult fictional librarian",
            "personality": "Thoughtful",
            "scenario": "A public library",
            "first_mes": "Welcome.",
        },
    }).encode("utf-8")


def png_card():
    def chunk(kind, data):
        checksum = zlib.crc32(kind + data)
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", checksum)

    return b"".join([
        b"\x89PNG\r\n\x1a\n",
        chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0)),
        chunk(b"tEXt", b"chara\x00" + base64.b64encode(card_json("PNG Picker Fixture"))),
        chunk(b"IDAT", zlib.compress(b"\x00\xbb\xdd\xee")),
        chunk(b"IEND", b""),
    ])


def pdf_fixture(page_count=21):
    """Build a valid, locally generated PDF with a different marker on each page."""
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        f"<< /Type /Pages /Count {page_count} /Kids ["
        .encode() + b" ".join(f"{4 + 2 * i} 0 R".encode() for i in range(page_count)) + b"] >>",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ]
    for index in range(page_count):
        page_number = index + 1
        contents = b"\n".join(
            f"BT /F1 17 Tf 35 {740 - row * 22} Td (Transit sheet {page_number} marker {row}) Tj ET".encode()
            for row in range(8)
        )
        objects.extend([
            f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents {5 + index * 2} 0 R "
            "/Resources << /Font << /F1 3 0 R >> >> >>".encode(),
            f"<< /Length {len(contents)} >>\nstream\n".encode() + contents + b"\nendstream",
        ])
    result = bytearray(b"%PDF-1.4\n")
    offsets = [0]
    for index, data in enumerate(objects, start=1):
        offsets.append(len(result))
        result.extend(f"{index} 0 obj\n".encode() + data + b"\nendobj\n")
    xref = len(result)
    result.extend(f"xref\n0 {len(offsets)}\n0000000000 65535 f \n".encode())
    for offset in offsets[1:]:
        result.extend(f"{offset:010d} 00000 n \n".encode())
    result.extend(f"trailer\n<< /Size {len(offsets)} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode())
    return bytes(result)


def remove_fixture(path, contents):
    if path.is_file() and path.stat().st_size == len(contents) and path.read_bytes() == contents:
        path.unlink()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("simulator", help="UDID of a booted iPhone simulator")
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--documents", action="store_true", help="Verify the chat attachment picker")
    modes.add_argument("--ocr", action="store_true", help="Verify PDF OCR progress, continuation and file retry")
    arguments = parser.parse_args()
    simulator = arguments.simulator
    storage = local_files_directory(simulator)
    output = Path(tempfile.mkdtemp(prefix="everly-files-picker-"))
    bundle = output / "picker.xcresult"
    print(f"Test artifacts: {output}", flush=True)
    if arguments.ocr:
        fixtures = {
            "Everly-QA-Transit.pdf": pdf_fixture(),
            "Everly-QA-Incomplete.json": b"{\"route\": ",
        }
        test = "testChatContinuesPDFOCRAndRetriesUnreadFile"
    elif arguments.documents:
        fixtures = {
            "Everly-QA-Guide.md": b"# Transit guide\nStart from the north gate.",
            "Everly-QA-Routes.csv": b"route,stop\nLakeside,Cedar Point",
        }
        test = "testChatImportsTwoFilesFromTheSystemPicker"
    else:
        fixtures = {
            "Everly-QA-JSON-Card.json": card_json("File Picker Fixture"),
            "Everly-QA-PNG-Card.png": png_card(),
        }
        test = "testLocalCharacterCardOpensInSystemPickerAndRequiresConfirmation"
    with ExitStack() as cleanup:
        for filename, contents in fixtures.items():
            fixture = storage / filename
            try:
                with fixture.open("xb") as stream:
                    stream.write(contents)
            except FileExistsError:
                raise SystemExit(f"The fixture name is already in use: {fixture}")
            cleanup.callback(remove_fixture, fixture, contents)
        with (output / "picker.log").open("w") as log:
            result = subprocess.run([
                "xcodebuild", "-project", "Everly.xcodeproj", "-scheme", "Everly",
                "-configuration", "Debug", "-destination", f"platform=iOS Simulator,id={simulator}",
                "-IDEPackageSupportDisableManifestSandbox=1", "-IDEPackageSupportDisablePluginExecutionSandbox=1",
                "OTHER_SWIFT_FLAGS=$(inherited) -disable-sandbox", "-parallel-testing-enabled", "NO",
                f"-only-testing:EverlyUITests/EverlyUITests/{test}",
                "-resultBundlePath", str(bundle), "test",
            ], cwd=Path(__file__).resolve().parents[1], stdout=log, stderr=subprocess.STDOUT)
        if result.returncode != 0:
            raise SystemExit(result.returncode)
        summary = json.loads(subprocess.check_output([
            "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(bundle),
        ], text=True))
        if summary["passedTests"] != 1 or summary["skippedTests"] != 0:
            raise SystemExit("The Files fixture test did not pass.")


if __name__ == "__main__":
    main()
