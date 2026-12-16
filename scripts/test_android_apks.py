import io
import unittest
import zipfile

from android_apks import ABIS, REQUIRED, check_native


def fixture(abi, omit=None, extra=None):
    data = io.BytesIO()
    size, machine = ABIS[abi]
    header = b"\x7fELF" + bytes([size, 1, 1]) + bytes(9) + bytes([3, 0, machine, 0])
    with zipfile.ZipFile(data, "w") as archive:
        for name in REQUIRED - {omit}:
            archive.writestr(f"lib/{abi}/{name}", header)
        if extra:
            archive.writestr(extra, header)
    return data


class AndroidSplits(unittest.TestCase):
    def test_complete(self):
        for abi in ABIS:
            check_native(fixture(abi), abi)

    def test_partial_second_abi(self):
        with self.assertRaisesRegex(ValueError, "unexpected"):
            check_native(fixture("arm64-v8a", extra="lib/armeabi-v7a/libmpv.so"), "arm64-v8a")

    def test_missing(self):
        for name in ("libflutter.so", "libapp.so", "libsqlite3.so", "libplayer.so", "libmpv.so"):
            with self.assertRaisesRegex(ValueError, name):
                check_native(fixture("armeabi-v7a", omit=name), "armeabi-v7a")

    def test_wrong_machine_or_class(self):
        for size, machine in ((2, 62), (1, 183)):
            apk = fixture("arm64-v8a")
            with zipfile.ZipFile(apk, "a") as archive:
                header = b"\x7fELF" + bytes([size, 1, 1]) + bytes(9) + bytes([3, 0, machine, 0])
                archive.writestr("lib/arm64-v8a/libextra.so", header)
            with self.assertRaisesRegex(ValueError, "wrong architecture"):
                check_native(apk, "arm64-v8a")
