#!/usr/bin/env python3
"""Safe regression tests for Windows PowerShell 5.1 scripts (no installation).

Run all compatibility checks with -I:
    python3 -I windows/tools/test_powershell_compat.py
Check only changed/new PowerShell files in CI:
    python3 -I windows/tools/test_powershell_compat.py --files file1.ps1 ...
PowerShell parsing also runs when pwsh (Windows or PowerShell 6+) is installed.
"""
import argparse
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BITDEFENDER = ROOT / "windows/tasks/Install_BitdefenderAgent.ps1"


def encoding_errors(path):
    """BOM-less UTF-8 non-ASCII is decoded as ANSI by Windows PowerShell 5.1."""
    data = path.read_bytes()
    if data.startswith(b"\xef\xbb\xbf"):
        return []
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError as exc:
        return [f"{path}: not valid UTF-8: {exc}"]
    return [f"{path}:{n}: non-ASCII without a UTF-8 BOM breaks Windows PowerShell 5.1"
            for n, line in enumerate(text.splitlines(), 1) if not line.isascii()]


def bitdefender_contract():
    """Protect the exact failure and the vendor package-name requirement."""
    source = BITDEFENDER.read_text(encoding="utf-8-sig")
    required = [
        "$SetupName = [System.Uri]::UnescapeDataString(($SetupUrl -split '/')[-1])",
        "$DownloadPath = Join-Path $WorkDir $SetupName",
        'Arguments = $argStr; UseShellExecute = $false; WorkingDirectory = $WorkDir',
        'Remove-Item -LiteralPath $WorkDir -Recurse -Force',
        "Get-Service -Name 'EPSecurityService'",
        '"/bdparams /silent"',
    ]
    errors = [f"{BITDEFENDER}: missing required installer contract: {line}"
              for line in required if line not in source]
    if "$DownloadPath = Join-Path $env:TEMP \"BitdefenderGZ_SetupDownloader.exe\"" in source:
        errors.append(f"{BITDEFENDER}: renamed setup downloader loses its embedded package configuration")
    return errors


def parser_errors(paths):
    if not shutil.which("pwsh"):
        print("NOTE: pwsh not installed; encoding and installer contract checks still ran.")
        return []
    parser = Path(__file__).with_name("test_powershell_parser.ps1")
    result = subprocess.run(["pwsh", "-NoProfile", "-File", str(parser), *map(str, paths)],
                            text=True, capture_output=True)
    if result.stdout:
        print(result.stdout, end="")
    if result.stderr:
        print(result.stderr, end="", file=sys.stderr)
    return ["PowerShell parser failed"] if result.returncode else []


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--files", nargs="+", help="Only these .ps1 files (for changed-file CI)")
    args = parser.parse_args()
    paths = [Path(p).resolve() for p in args.files] if args.files else [BITDEFENDER]
    paths = [p for p in paths if p.suffix.lower() == ".ps1"]
    errors = []
    for path in paths:
        if not path.is_file():
            errors.append(f"Missing PowerShell file: {path}")
        else:
            errors.extend(encoding_errors(path))
    if not args.files:
        errors.extend(bitdefender_contract())
    if paths:
        errors.extend(parser_errors(paths))
    if errors:
        print("FAIL: Windows PowerShell compatibility", file=sys.stderr)
        print("\n".join(errors), file=sys.stderr)
        return 1
    print(f"PASS: {len(paths)} PowerShell file(s); ASCII/UTF-8 BOM safe, parser OK"
          + ("; Bitdefender installer contract OK" if not args.files else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
