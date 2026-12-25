"""Run Inno Setup against a disposable per-user installation, never the live AppId."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
import uuid
import winreg


ROOT = Path(__file__).resolve().parents[1]
SILENT = ["/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/NOCLOSEAPPLICATIONS"]


def run_tool(args, *, env=None):
    return subprocess.run(
        args, capture_output=True, env=env, timeout=90,
        creationflags=subprocess.CREATE_NO_WINDOW,
    )


def compiler():
    candidates = [
        os.environ.get("PURENOTE_ISCC"), shutil.which("iscc"),
        r"F:\dev\inno\app\ISCC.exe",
    ]
    for base in ("ProgramFiles(x86)", "ProgramFiles"):
        for version in ("7", "6"):
            candidates.append(Path(os.environ.get(base, "")) / f"Inno Setup {version}/ISCC.exe")
    return next(str(p) for p in candidates if p and Path(p).is_file())


def tail(path):
    data = path.read_bytes()
    encoding = "utf-16" if data.startswith(b"\xff\xfe") else "utf-8-sig"
    return "\n".join(line[25:] for line in data.decode(encoding, "replace").splitlines()
                     if any(k in line for k in ("uninstall log", "CreateFile failed",
                                                "PureNote:", "Fatal exception", "Error:")))


class WindowsInstallerTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="PureNote Inno ")
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name).resolve()
        if FULL_PAYLOAD:
            self.payload = FULL_PAYLOAD
        else:
            self.payload = self.base / "payload"
            self.payload.mkdir()
            (self.payload / "PureNote.exe").write_bytes(b"fixture-v2")
        self.assertTrue((self.payload / "PureNote.exe").is_file())
        self.original = self.base / "Programs" / "PureNote"
        self.real = self.base / "moved 测试" / "PureNote"
        self.real.parent.mkdir()
        self.app_id = "PureNoteFixture-" + uuid.uuid4().hex
        self.key = (r"Software\Microsoft\Windows\CurrentVersion\Uninstall"
                    + "\\" + self.app_id + "_is1")
        self.setup = self.base / "PureNote-windows-setup.exe"
        self.compile_fixture()
        self.addCleanup(self.uninstall_fixture)

    def compile_fixture(self):
        source = (ROOT / "installer/Recording.iss").read_text(encoding="utf-8-sig")
        identity = "AppId={{B7E1C4A2-9F3D-4C6E-8A1B-2D5E6F708192}"
        self.assertEqual(source.count(identity), 1)
        source = source.replace(identity, "AppId=" + self.app_id)
        source = source.replace(r"{localappdata}\Programs\PureNote", str(self.original))
        source = source.replace("{autoprograms}", str(self.base / "menu"))
        source = source.replace("{autodesktop}", str(self.base / "desktop"))
        source = source.replace('"' + "..\\release\\version.iss" + '"',
                                '"' + str(ROOT / "release/version.iss") + '"')
        source = source.replace(r"..\app\windows\runner\resources\app_icon.ico",
                                str(ROOT / "app/windows/runner/resources/app_icon.ico"))
        self.assertNotIn("{localappdata}", source)
        self.assertNotIn("{autodesktop}", source)
        self.assertNotIn("{autoprograms}", source)
        script = self.base / "test.iss"
        script.write_text(source, encoding="utf-8-sig")
        result = run_tool([compiler(), "/Q", f"/DBuildDir={self.payload}",
                           f"/DPublishDir={self.base}", str(script)])
        self.assertEqual(result.returncode, 0, (result.stdout + result.stderr)[-720:])

    def install(self, name):
        log = self.base / (name + ".log")
        result = run_tool([str(self.setup), *SILENT, f"/LOG={log}"])
        self.assertEqual(result.returncode, 0, tail(log) if log.exists() else name)
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, self.key) as key:
            return Path(winreg.QueryValueEx(key, "InstallLocation")[0])

    def uninstall_fixture(self):
        for path in (self.real, self.original):
            exe = path / "unins000.exe"
            if exe.is_file() and exe.resolve().is_relative_to(self.base):
                result = run_tool([str(exe), *SILENT])
                self.assertEqual(result.returncode, 0)
                # Inno may finish removing its executable in a helper process.
                for _ in range(50):
                    if not exe.exists():
                        break
                    time.sleep(0.1)
                self.assertFalse(exe.exists())
                break

    def check_payload(self, installed):
        for source in self.payload.rglob("*"):
            if source.is_file():
                relative = source.relative_to(self.payload)
                self.assertEqual(hashlib.sha256((installed / relative).read_bytes()).digest(),
                                 hashlib.sha256(source.read_bytes()).digest(), str(relative))

    def test_upgrade_relocated_installation_and_uninstall(self):
        self.assertEqual(self.install("fresh"), self.original)
        self.check_payload(self.original)
        self.assertTrue((self.original / "unins000.dat").is_file())
        # Simulate a legacy installation containing recording.exe plus user data
        # relocated behind an NTFS junction before running an in-place upgrade.
        (self.original / "PureNote.exe").unlink()
        (self.original / "recording.exe").write_bytes(b"fixture-legacy-v1")
        (self.original / "preserve.md").write_bytes(b"user note")
        self.original.rename(self.real)
        env = dict(os.environ, PN_LINK=str(self.original), PN_TARGET=str(self.real))
        link = run_tool(["powershell.exe", "-NoProfile", "-Command",
                         "$ErrorActionPreference='Stop'; New-Item -ItemType Junction "
                         "-Path $env:PN_LINK -Target $env:PN_TARGET | Out-Null"], env=env)
        self.assertEqual(link.returncode, 0, link.stderr[-360:])
        self.assertEqual(self.original.resolve(), self.real)
        self.assertEqual(self.install("upgrade"), self.real)
        self.check_payload(self.real)
        self.assertFalse((self.real / "recording.exe").exists())
        self.assertTrue((self.real / "PureNote.exe").is_file())
        self.assertEqual(self.install("repeat"), self.real)
        self.assertEqual(list(self.real.glob("unins*.dat")), [self.real / "unins000.dat"])
        self.uninstall_fixture()
        self.assertFalse((self.real / "PureNote.exe").exists())
        self.assertFalse((self.real / "recording.exe").exists())
        self.assertFalse((self.real / "unins000.dat").exists())
        self.assertEqual(self.original.resolve(), self.real)
        self.assertEqual((self.real / "preserve.md").read_bytes(), b"user note")
        with self.assertRaises(FileNotFoundError):
            winreg.OpenKey(winreg.HKEY_CURRENT_USER, self.key)


FULL_PAYLOAD = None
if __name__ == "__main__":
    if sys.argv[1:2] == ["--payload"]:
        FULL_PAYLOAD = Path(sys.argv[2]).resolve(strict=True)
        del sys.argv[1:3]
    unittest.main()
