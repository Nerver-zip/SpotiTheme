"""Exercise LSPatch signing arguments without ADB or real credentials."""
from pathlib import Path
import os
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
INSTALLER = ROOT / "installer"

MOCK_APKSIGNER = r'''#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == sign ]]
shift
output=""
source=""
while (($#)); do
    if [[ "$1" == --out ]]; then output="$2"; shift 2; else source="$1"; shift; fi
done
[[ -n "$output" && -n "$source" ]]
cp "$source" "$output"
'''

MOCK_KEYTOOL = r'''#!/usr/bin/env bash
set -euo pipefail
while (($#)); do
    if [[ "$1" == -keystore ]]; then : > "$2"; shift 2; else shift; fi
done
'''


class SigningTest(unittest.TestCase):
    def invoke(self, setup, check, stdin=""):
        with tempfile.TemporaryDirectory(prefix="spotitheme-signing-test-") as temporary:
            root = Path(temporary)
            work = root / "work"
            mock_bin = root / "bin"
            mock_bin.mkdir()
            base = root / "base.apk"
            split = root / "split.apk"
            module = root / "module.apk"
            trace = root / "commands.trace"
            for path in (base, split, module):
                path.write_bytes(path.name.encode())
            apksigner = mock_bin / "apksigner"
            keytool = mock_bin / "keytool"
            apksigner.write_text(MOCK_APKSIGNER)
            keytool.write_text(MOCK_KEYTOOL)
            apksigner.chmod(0o755)
            keytool.chmod(0o755)

            script = '''set -euo pipefail
source "$INSTALLER_ROOT/lib/ui.sh"
source "$INSTALLER_ROOT/lib/lspatch.sh"
INSTALLER="$INSTALLER_ROOT"
WORK="$MOCK_WORK"
MODULE_APK="$MOCK_MODULE"
APKSIGNER="$MOCK_APKSIGNER"
INPUT_APKS=("$MOCK_BASE" "$MOCK_SPLIT")
python3() {
    if [[ "$1" == *patch_provider_queries.py ]]; then
        printf 'patcher:%s\\n' "$*" >> "$TRACE"
        cp "$2" "$3"
    else
        command python3 "$@"
    fi
}
java() {
    printf 'java:%s\\n' "$*" >> "$TRACE"
''' + check + '''
}
''' + setup + '''
mkdir -p "$WORK/patched"
patch_split_set
'''
            env = dict(
                os.environ,
                PATH=f"{mock_bin}:{os.environ.get('PATH', '')}",
                INSTALLER_ROOT=str(INSTALLER),
                MOCK_WORK=str(work),
                MOCK_MODULE=str(module),
                MOCK_APKSIGNER=str(apksigner),
                MOCK_BASE=str(base),
                MOCK_SPLIT=str(split),
                TRACE=str(trace),
            )
            result = subprocess.run(
                ["bash", "-c", script], env=env, input=stdin,
                text=True, capture_output=True,
            )
            return result, trace.read_text() if trace.exists() else ""

    def test_default_uses_staged_signed_splits_and_no_custom_key(self):
        result, trace = self.invoke("", '''args=("$@")
[[ "${args[1]}" == "$INSTALLER/vendor/lspatch.jar" ]]
[[ "${args[2]}" == "$WORK/lspatch-input/base.apk" ]]
[[ "${args[3]}" == "$WORK/lspatch-input/split.apk" ]]
[[ "${args[4]}" == -l && "${args[5]}" == 2 ]]
[[ "${args[6]}" == -m && "${args[7]}" == "$MODULE_APK" ]]
[[ "${args[*]}" != *' -k '* ]]''')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("patcher:", trace)
        self.assertIn("java:", trace)
        self.assertTrue((Path(os.environ.get("TMPDIR", "/tmp")) / "does-not-exist").parent.exists())
        self.assertNotIn("temporary-pass", result.stdout + result.stderr)

    def test_custom_signing_keeps_arguments_and_reads_passwords_silently(self):
        with tempfile.TemporaryDirectory() as directory:
            key = Path(directory) / "signing key.jks"
            key.touch()
            setup = 'SPOTITHEME_KEYSTORE=' + repr(str(key)) + '\nSPOTITHEME_KEY_ALIAS="test alias"'
            result, trace = self.invoke(setup, '''args=("$@")
[[ "${args[8]}" == -k ]]
[[ "${args[9]}" == "$SPOTITHEME_KEYSTORE" ]]
[[ "${args[10]}" == 'dummy store' ]]
[[ "${args[11]}" == 'test alias' ]]
[[ "${args[12]}" == 'dummy key' ]]''', 'dummy store\ndummy key\n')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertNotIn("dummy store", result.stdout + result.stderr)
            self.assertNotIn("dummy key", result.stdout + result.stderr)
            self.assertIn("lspatch-input/base.apk", trace)

    def test_missing_keystore_rejected_before_lspatch(self):
        result, trace = self.invoke('SPOTITHEME_KEYSTORE=/missing/key.jks', 'exit 99')
        self.assertEqual(result.returncode, 1)
        self.assertIn("does not exist", result.stderr)
        self.assertNotIn("java:", trace)

    def test_missing_alias_rejected_before_lspatch(self):
        with tempfile.NamedTemporaryFile() as key:
            result, trace = self.invoke('SPOTITHEME_KEYSTORE=' + repr(key.name), 'exit 99')
            self.assertEqual(result.returncode, 1)
            self.assertIn("SPOTITHEME_KEY_ALIAS", result.stderr)
            self.assertNotIn("java:", trace)

    def test_verify_lspatch_accepts_vendored_checksum_and_rejects_mismatch(self):
        with tempfile.TemporaryDirectory(prefix="spotitheme-verify-test-") as temporary:
            root = Path(temporary)
            mock_bin = root / "bin"
            mock_bin.mkdir()
            for tool in ("java", "keytool", "apksigner"):
                path = mock_bin / tool
                path.write_text("#!/usr/bin/env bash\nexit 0\n")
                path.chmod(0o755)
            fake_installer = root / "installer"
            (fake_installer / "vendor").mkdir(parents=True)
            (fake_installer / "vendor" / "lspatch.jar").write_bytes(b"corrupted")

            env = dict(
                os.environ,
                PATH=f"{mock_bin}:{os.environ.get('PATH', '')}",
                APKSIGNER=str(mock_bin / "apksigner"),
                INSTALLER_ROOT=str(INSTALLER),
                FAKE_INSTALLER=str(fake_installer),
            )
            ok = subprocess.run(
                ["bash", "-c", 'set -euo pipefail; source "$INSTALLER_ROOT/lib/ui.sh"; source "$INSTALLER_ROOT/lib/lspatch.sh"; INSTALLER="$INSTALLER_ROOT"; REPO="$INSTALLER_ROOT/.."; verify_lspatch'],
                env=env, text=True, capture_output=True,
            )
            self.assertEqual(ok.returncode, 0, ok.stderr)

            bad = subprocess.run(
                ["bash", "-c", 'set -euo pipefail; source "$INSTALLER_ROOT/lib/ui.sh"; source "$INSTALLER_ROOT/lib/lspatch.sh"; INSTALLER="$FAKE_INSTALLER"; REPO="$FAKE_INSTALLER/.."; verify_lspatch'],
                env=env, text=True, capture_output=True,
            )
            self.assertEqual(bad.returncode, 1)
            self.assertIn("Vendored LSPatch checksum mismatch.", bad.stderr)

    def _run_preflight(self, mock_bin, extra_env=None, path_prefix=None):
        env = dict(os.environ)
        for key in ("ANDROID_HOME", "ANDROID_SDK_ROOT", "APKSIGNER", "SPOTITHEME_SERIAL"):
            env.pop(key, None)
        path_parts = []
        if path_prefix:
            path_parts.append(str(path_prefix))
        path_parts.extend([str(mock_bin), "/usr/bin", "/bin"])
        env["PATH"] = ":".join(path_parts)
        if extra_env:
            env.update(extra_env)
        return subprocess.run(
            ["bash", str(INSTALLER / "install.sh"), "--rootless", "--check"],
            env=env, text=True, capture_output=True,
        )

    def _make_preflight_bin(self, root):
        mock_bin = root / "bin"
        mock_bin.mkdir()
        for tool in ("java", "keytool"):
            path = mock_bin / tool
            path.write_text("#!/usr/bin/env bash\nexit 0\n")
            path.chmod(0o755)
        adb = mock_bin / "adb"
        adb.write_text(
            "#!/usr/bin/env bash\n"
            "set -euo pipefail\n"
            "if [[ \"${1:-}\" == devices ]]; then\n"
            "  printf 'List of devices attached\\r\\nZY22LQVBQX\\tdevice\\r\\n\\r\\n'\n"
            "  exit 0\n"
            "fi\n"
            "if [[ \"${1:-}\" == -s && \"${2:-}\" == ZY22LQVBQX ]]; then shift 2; fi\n"
            "case \"$*\" in\n"
            "  'shell dumpsys package com.spotify.music')\n"
            "    printf '    versionCode=146555520 minSdk=28 targetSdk=35\\r\\n    versionName=9.1.86.2432\\r\\n' ;;\n"
            "  'shell su -c id') exit 1 ;;\n"
            "  *) exit 2 ;;\n"
            "esac\n"
        )
        adb.chmod(0o755)
        return mock_bin

    def test_preflight_missing_sdk_fails_with_explanatory_error_never_silently(self):
        with tempfile.TemporaryDirectory(prefix="spotitheme-missing-sdk-") as temporary:
            root = Path(temporary)
            mock_bin = self._make_preflight_bin(root)

            unset_result = self._run_preflight(mock_bin)
            self.assertEqual(unset_result.returncode, 1)
            self.assertIn("Android SDK apksigner not found.", unset_result.stderr)

            bad_sdk_result = self._run_preflight(
                mock_bin, extra_env={"ANDROID_HOME": str(root / "does-not-exist")},
            )
            self.assertEqual(bad_sdk_result.returncode, 1)
            self.assertIn("Android SDK apksigner not found.", bad_sdk_result.stderr)

    def test_preflight_succeeds_with_apksigner_bat_in_sdk_and_on_path(self):
        with tempfile.TemporaryDirectory(prefix="spotitheme-bat-sdk-") as temporary:
            root = Path(temporary)
            mock_bin = self._make_preflight_bin(root)
            build_tools = root / "sdk" / "build-tools" / "35.0.0"
            build_tools.mkdir(parents=True)
            apksigner_bat = build_tools / "apksigner.bat"
            apksigner_bat.write_text("#!/usr/bin/env bash\nexit 0\n")
            apksigner_bat.chmod(0o755)

            via_sdk = self._run_preflight(mock_bin, extra_env={"ANDROID_HOME": str(root / "sdk")})
            self.assertEqual(via_sdk.returncode, 0, via_sdk.stderr)
            self.assertIn("Spotify: 9.1.86.2432 (146555520)", via_sdk.stdout)
            self.assertIn("Install mode: rootless", via_sdk.stdout)

            via_path = self._run_preflight(mock_bin, path_prefix=build_tools)
            self.assertEqual(via_path.returncode, 0, via_path.stderr)
            self.assertIn("Spotify: 9.1.86.2432 (146555520)", via_path.stdout)
            self.assertIn("Install mode: rootless", via_path.stdout)


if __name__ == "__main__":
    unittest.main()
