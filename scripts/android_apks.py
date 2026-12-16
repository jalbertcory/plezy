"""Build and verify the personal fork's Android release splits."""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import zipfile

from pubspec_version import parse_pubspec_version

ROOT = Path(__file__).resolve().parents[1]
PROJECTOR_CERT = "67d8765ea4dfe9d425825d9736a634e39e52dfa297fdc663244d55499b643dac"
# ELF class and e_machine for little-endian Android shared objects.
ABIS = {"armeabi-v7a": (1, 40), "arm64-v8a": (2, 183), "x86_64": (2, 62)}
# FlutterPluginConstants.ABI_VERSION in Flutter 3.47.1 reserves 3 for x86.
VERSION_OFFSETS = {"armeabi-v7a": 1000, "arm64-v8a": 2000, "x86_64": 4000}
REQUIRED = {
    f"lib{name}.so" for name in (
        "flutter", "app", "sqlite3", "mpv", "player", "c++_shared", "asskt",
        "dovi_bridge", "ffmpegJNI", "avcodec", "avdevice", "avfilter",
        "avformat", "avutil", "swresample", "swscale",
    )
}


def check_native(apk, abi):
    seen = set()
    with zipfile.ZipFile(apk) as archive:
        for entry in archive.infolist():
            path = entry.filename
            if not path.startswith("lib/") or entry.is_dir():
                continue
            prefix, name = path.rsplit("/", 1)
            if prefix != f"lib/{abi}" or name in seen:
                raise ValueError(f"{apk}: unexpected or duplicate entry {path}")
            seen.add(name)
            with archive.open(entry) as lib:
                header = lib.read(20)
            elf_class, machine = ABIS[abi]
            if (len(header) != 20 or header[:7] != b"\x7fELF" + bytes([elf_class, 1, 1])
                    or header[16:20] != bytes([3, 0, machine, 0])):
                raise ValueError(f"{apk}: invalid ELF or wrong architecture in {path}")
    if REQUIRED - seen:
        raise ValueError(f"{apk}: missing {sorted(REQUIRED - seen)}")


def check_package(badging, abi, version):
    name, build = version.split("+")
    expected = ("com.edde746.plezy", str(int(build) + VERSION_OFFSETS[abi]), name)
    package = re.search(
        r"^package: name='([^']+)' versionCode='([0-9]+)' versionName='([^']+)'",
        badging, re.MULTILINE,
    )
    if not package or package.groups() != expected:
        raise ValueError(f"{abi}: expected package, code and version {expected}, "
                         f"got {package.groups() if package else 'no package metadata'}")


def verify(apk, abi, tools, expected_cert, version):
    check_native(apk, abi)
    badging = subprocess.check_output([tools / "aapt", "dump", "badging", apk], text=True)
    check_package(badging, abi, version)
    subprocess.run([tools / "zipalign", "-c", "-P", "16", "4", apk], check=True)
    report = subprocess.check_output(
        [tools / "apksigner", "verify", "--print-certs", apk], text=True
    )
    certs = re.findall(r"^Signer #\d+ certificate SHA-256 digest: ([0-9a-f]{64})$",
                       report, re.MULTILINE)
    if len(certs) != 1 or (expected_cert and certs[0] != expected_cert):
        raise ValueError(f"{apk}: unexpected signer {certs}, do not uninstall to bypass")
    print(f"Verified {apk.name}, signer SHA-256 {certs[0]}")
    return certs[0]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ci", action="store_true", help="allow ephemeral CI signing")
    args = parser.parse_args()
    os.chdir(ROOT)
    if "AMAZON" in os.environ:
        parser.error("Unset AMAZON for the three-ABI build")
    sdk = Path(os.getenv("ANDROID_HOME") or os.getenv("ANDROID_SDK_ROOT")
               or Path.home() / "Library/Android/sdk")
    versions = [p for p in (sdk / "build-tools").iterdir()
                if re.fullmatch(r"\d+\.\d+\.\d+", p.name)]
    tools = max(versions, key=lambda p: tuple(map(int, p.name.split("."))))
    version, _ = parse_pubspec_version(Path("pubspec.yaml").read_text())
    output = Path("build/verified-apks")
    output.mkdir(parents=True, exist_ok=True)
    for old in output.glob("Plezy-*.apk"):
        old.unlink()
    source = Path("build/app/outputs/flutter-apk")
    splits = {abi: source / f"app-{abi}-release.apk" for abi in ABIS}
    for apk in splits.values():
        apk.unlink(missing_ok=True)

    subprocess.run(["flutter", "pub", "get", "--enforce-lockfile", "--no-example"], check=True)
    subprocess.run(["flutter", "build", "apk", "--no-pub", "--release", "--split-per-abi",
                    "--target-platform", "android-arm,android-arm64,android-x64"], check=True)
    cert = None if args.ci else PROJECTOR_CERT
    label = "CI-only" if args.ci else "local"
    with tempfile.TemporaryDirectory(dir=output) as staging:
        for abi, apk in splits.items():
            dest = Path(staging) / f"Plezy-{version}-{abi}-{label}.apk"
            shutil.copyfile(apk, dest)
            cert = verify(dest, abi, tools, cert, version)
        for apk in Path(staging).glob("*.apk"):
            apk.rename(output / apk.name)
    print(f"APKs ready in {output}")


if __name__ == "__main__":
    main()
