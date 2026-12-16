"""Verify and launch the MacUSBIP macOS installer package."""

from __future__ import annotations

import argparse
import hashlib
import os
import shlex
import subprocess
import sys
import tempfile
import zipfile
from contextlib import contextmanager
from importlib.resources import as_file, files
from pathlib import Path
from typing import Iterator

__version__ = "0.1.58"
_ARCHIVE_NAME = "MacUSBIP-0.1.58.pkg.zip"
_PKG_NAME = "MacUSBIP-0.1.58.pkg"
_ARCHIVE_SHA256 = "2659553b6df2324b89447fc2c7e67809e1dd7d376628b55ed06b040a3a17b8d8"
_PKG_SHA256 = "8e385bbdcaac65d98fe84c6edc20785a89d20860ab6d4564cc24743db531fcc7"


class InstallerError(RuntimeError):
    """An integrity check or macOS installation step failed."""


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


@contextmanager
def _verified_pkg() -> Iterator[Path]:
    if sys.platform != "darwin":
        raise InstallerError("MacUSBIP can only be installed on macOS.")

    archive_resource = files("macusbip").joinpath("data", _ARCHIVE_NAME)
    with as_file(archive_resource) as archive_path:
        archive_path = Path(archive_path)
        if _sha256(archive_path) != _ARCHIVE_SHA256:
            raise InstallerError("Bundled ZIP failed its SHA-256 integrity check.")

        with zipfile.ZipFile(archive_path) as archive:
            entries = [item for item in archive.infolist() if not item.is_dir()]
            if len(entries) != 1 or entries[0].filename != _PKG_NAME:
                raise InstallerError("Bundled ZIP has an unexpected file layout.")

        with tempfile.TemporaryDirectory(prefix="macusbip-") as temp_dir:
            destination = Path(temp_dir)
            subprocess.run(
                ["/usr/bin/ditto", "-x", "-k", "--sequesterRsrc", str(archive_path), str(destination)],
                check=True,
            )
            pkg_path = destination / _PKG_NAME
            if not pkg_path.is_file() or _sha256(pkg_path) != _PKG_SHA256:
                raise InstallerError("Extracted PKG failed its SHA-256 integrity check.")
            yield pkg_path


def verify() -> None:
    """Check the pinned bytes and report the local Apple signature status."""
    with _verified_pkg() as pkg_path:
        print("Embedded PKG SHA-256 matches the pinned release checksum.")
        signature = subprocess.run(
            ["/usr/sbin/pkgutil", "--check-signature", str(pkg_path)], check=False, text=True
        )
        stapling = subprocess.run(
            ["/usr/bin/xcrun", "stapler", "validate", str(pkg_path)], check=False, text=True
        )
        if signature.returncode or stapling.returncode:
            print(
                "Warning: Apple signature or stapling validation reported a problem on this Mac. "
                "The PKG was not modified; Installer will perform its own checks when launched.",
                file=sys.stderr,
            )
        else:
            print("Apple package signature and stapled ticket validated.")


def install() -> None:
    """Launch Apple's installer with the byte-verified, untouched embedded PKG."""
    with _verified_pkg() as pkg_path:
        print("PKG bytes verified. Starting Apple's installer; macOS will validate and authorize it.")
        installer_command = ["/usr/sbin/installer", "-pkg", str(pkg_path), "-target", "/"]
        if os.geteuid() == 0:
            subprocess.run(installer_command, check=True)
            return

        shell_command = " ".join(shlex.quote(part) for part in installer_command)
        apple_script_string = '"' + shell_command.replace("\\", "\\\\").replace('"', '\\"') + '"'
        subprocess.run(
            ["/usr/bin/osascript", "-e", f"do shell script {apple_script_string} with administrator privileges"],
            check=True,
        )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="macusbip", description=__doc__)
    parser.add_argument(
        "action",
        nargs="?",
        choices=("install", "verify"),
        default="install",
        help="install the embedded PKG (default) or verify its bytes and report Apple validation",
    )
    args = parser.parse_args(argv)
    try:
        verify() if args.action == "verify" else install()
    except (InstallerError, OSError, subprocess.CalledProcessError, zipfile.BadZipFile) as exc:
        print(f"macusbip: {exc}", file=sys.stderr)
        return 1
    return 0


__all__ = ["InstallerError", "__version__", "main"]
