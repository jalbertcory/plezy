# Personal Android APKs

From the repository root, with Python 3.10+, Flutter 3.47.1 on PATH, JDK 21,
and the Android SDK (Build Tools 35+ and CMake 4.1.2) available, run

```sh
python3 scripts/android_apks.py
```

On this Mac, from the checkout containing the script, use this command to
select the installed toolchain without changing the shell profile.

```sh
env -u AMAZON PATH="$HOME/Documents/code/toolchains/flutter-3.47.1/bin:$PATH" \
  JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home" \
  ANDROID_HOME="$HOME/Library/Android/sdk" ANDROID_SDK_ROOT="$HOME/Library/Android/sdk" \
  python3 scripts/android_apks.py
```

Use the Android Studio SDK on this Mac. Set ANDROID_HOME to the same SDK
Flutter uses. Leave AMAZON unset. For the existing installation use the
original Mac account with its existing debug keystore and no release
key.properties override. If the keystore is missing, restore the original
from backup before building. A newly generated key will fail the local check.

Use only the matching file from **build/verified-apks** after success.

| Device | Example for 2.26.0+160 |
| --- | --- |
| Valerion projector, 32-bit Android TV or Fire TV | Plezy-2.26.0+160-armeabi-v7a-local.apk |
| 64-bit ARM Android including TV | Plezy-2.26.0+160-arm64-v8a-local.apk |
| x86_64 Android | Plezy-2.26.0+160-x86_64-local.apk |

Choose by Android OS ABI, even on a 64-bit CPU. A single Flutter target can
leave other ABIs with playback libraries but no engine, application or SQLite.
The script splits all three in one invocation, rejects foreign libraries,
checks the application ID, version name, split version code, ELF headers,
required libraries, ZIP alignment and signatures, and
requires the same signer throughout. Update the required list and tests when
changing native dependencies. Run tests with
`python3 -m unittest discover -s scripts -p test_android_apks.py`.

## Updates and CI

Keep com.edde746.plezy, the same ABI, a nondecreasing installed version code
and the original signing certificate. Flutter adds ABI offsets to split version
codes (+1000 for armeabi-v7a, +2000 for arm64-v8a, +4000 for x86_64).
The filename contains the pubspec version, so switching back to an
unsplit build can be a downgrade. The local script pins certificate SHA-256
`67d8765ea4dfe9d425825d9736a634e39e52dfa297fdc663244d55499b643dac`.
Back up the original key privately with encryption and restricted access.
Debug keystore passwords offer little protection. Keep signing on the Mac.
If the signer differs, stop. Uninstalling clears app data and install -r
cannot bypass a signer mismatch.

In GitHub Actions open **Fork Android APKs**, choose the successful main push,
PR or manual run, and download the Plezy-CI-only artifact. Extract the ZIP.
These release-mode APKs use the runner's temporary debug key. Use them only
on clean test installations. They cannot update the projector and may not
update each other. For an update, review the trusted commit and rebuild it
locally. Never use --ci for that. No release, deployment or signing secret
is involved. Keep these personal builds private.
