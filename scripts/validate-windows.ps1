$ErrorActionPreference = "Stop"

$RepoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $RepoRoot

$Failures = New-Object System.Collections.Generic.List[string]

function Report-Pass { param([string]$Msg) Write-Host "[PASS] $Msg" -ForegroundColor Green }
function Report-Skip { param([string]$Msg) Write-Host "[SKIP] $Msg" -ForegroundColor Yellow }
function Report-Fail {
    param([string]$Msg)
    Write-Host "[FAIL] $Msg" -ForegroundColor Red
    $script:Failures.Add($Msg) | Out-Null
}

# 1. Required files check
$RequiredFiles = @(
    ".gitattributes",
    ".gitignore",
    "project.yml",
    "Config/Info.plist",
    "ExportOptions.plist",
    "codemagic.yaml",
    ".github/workflows/core-swiftpm.yml",
    ".github/workflows/ios.yml",
    "App/Resources/Assets.xcassets/Contents.json",
    "App/Resources/Assets.xcassets/AccentColor.colorset/Contents.json",
    "App/Resources/Assets.xcassets/AppIcon.appiconset/Contents.json",
    "App/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png",
    "App/Resources/Localizable.xcstrings",
    "scripts/ci-pick-sim.sh",
    "scripts/validate-windows.ps1",
    "README.md"
)

$Missing = @()
foreach ($Rel in $RequiredFiles) {
    if (-not (Test-Path -LiteralPath $Rel)) {
        $Missing += $Rel
    }
}
if ($Missing.Count -eq 0) {
    Report-Pass "Required config, workflow, script, and resource files exist ($($RequiredFiles.Count))"
} else {
    Report-Fail ("Missing required files: " + ($Missing -join ", "))
}

# 2. Forbidden / secret files check
$ForbiddenPatterns = @("*.p8", "*.p12", "*.cer", "*.csr", "*.mobileprovision", "*.provisionprofile", "*.ipa")
$FoundForbidden = @()
Get-ChildItem -Recurse -File -Force | Where-Object {
    $_.FullName -notmatch "\\\.git\\" -and $_.FullName -notmatch "\\\.build\\"
} | ForEach-Object {
    foreach ($Pat in $ForbiddenPatterns) {
        if ($_.Name -like $Pat) {
            $FoundForbidden += $_.FullName
        }
    }
}
if ($FoundForbidden.Count -eq 0) {
    Report-Pass "No signing secrets or build IPAs present in workspace"
} else {
    Report-Fail ("Forbidden files found: " + ($FoundForbidden -join ", "))
}

# Verify .gitignore covers critical entries
if (Test-Path ".gitignore") {
    $GitIgnore = Get-Content ".gitignore" -Raw
    $ExpectedIgnore = @("*.xcodeproj/", "DerivedData/", "*.ipa", "*.xcresult/", "*.p8", "*.p12", "*.mobileprovision")
    $MissingIgnore = @($ExpectedIgnore | Where-Object { $GitIgnore -notlike "*$_*" })
    if ($MissingIgnore.Count -eq 0) {
        Report-Pass ".gitignore blocks generated Xcode projects, artifacts, and signing secrets"
    } else {
        Report-Fail (".gitignore missing patterns: " + ($MissingIgnore -join ", "))
    }
}

# 3. Line endings (LF) check on text files
$TextExtensions = @(".swift", ".yml", ".yaml", ".plist", ".json", ".xcstrings", ".sh", ".ps1", ".md", ".txt")
$CrlfFiles = @()
Get-ChildItem -Recurse -File -Force | Where-Object {
    $_.FullName -notmatch "\\\.git\\" -and $_.FullName -notmatch "\\\.build\\"
} | ForEach-Object {
    if ($TextExtensions -contains $_.Extension -or $_.Name -eq ".gitattributes" -or $_.Name -eq ".gitignore") {
        $Bytes = [System.IO.File]::ReadAllBytes($_.FullName)
        for ($i = 0; $i -lt ($Bytes.Length - 1); $i++) {
            if ($Bytes[$i] -eq 13 -and $Bytes[$i + 1] -eq 10) {
                $CrlfFiles += $_.FullName.Substring($RepoRoot.Length + 1)
                break
            }
        }
    }
}
if ($CrlfFiles.Count -eq 0) {
    Report-Pass "All checked text files use LF line endings"
} else {
    Report-Fail ("CRLF detected in: " + ($CrlfFiles -join ", "))
}

# 4. Python-backed YAML, JSON, Plist, and PNG IHDR checks
$PythonCmd = Get-Command python -ErrorAction SilentlyContinue
if (-not $PythonCmd) {
    $PythonCmd = Get-Command python3 -ErrorAction SilentlyContinue
}

if ($PythonCmd) {
    $PyCode = @'
import json
import pathlib
import plistlib
import struct
import sys

errors = []

# YAML check (optional PyYAML)
try:
    import yaml
    yaml_files = [
        "project.yml",
        "codemagic.yaml",
        ".github/workflows/core-swiftpm.yml",
        ".github/workflows/ios.yml",
    ]
    parsed = {}
    for rel in yaml_files:
        p = pathlib.Path(rel)
        if not p.exists():
            continue
        with p.open("r", encoding="utf-8") as f:
            parsed[rel] = yaml.safe_load(f)
    proj = parsed.get("project.yml") or {}
    opts = proj.get("options") or {}
    if opts.get("projectFormat") != "xcode27_0":
        errors.append(f"project.yml options.projectFormat != xcode27_0 ({opts.get('projectFormat')})")
    target = ((proj.get("targets") or {}).get("PesoFotos") or {})
    tbase = ((target.get("settings") or {}).get("base") or {})
    gen_plist = tbase.get("GENERATE_INFOPLIST_FILE")
    if gen_plist not in (False, "NO"):
        errors.append(f"project.yml PesoFotos GENERATE_INFOPLIST_FILE must be NO, got {gen_plist!r}")
    if tbase.get("INFOPLIST_FILE") != "Config/Info.plist":
        errors.append("project.yml PesoFotos INFOPLIST_FILE must be Config/Info.plist")
    deps = target.get("dependencies") or []
    if not any(isinstance(d, dict) and d.get("sdk") == "libsqlite3.tbd" for d in deps):
        errors.append("project.yml PesoFotos missing sdk: libsqlite3.tbd")
    if "info" in target:
        errors.append("project.yml PesoFotos must not define an info: block when Config/Info.plist is managed directly")
    cm = parsed.get("codemagic.yaml") or {}
    dbg = ((cm.get("workflows") or {}).get("ios-debug-ci") or {})
    if "test_report" in dbg:
        errors.append("codemagic.yaml test_report must be inside a script step, not workflow root")
    dbg_scripts = dbg.get("scripts") or []
    if not any(isinstance(s, dict) and "test_report" in s for s in dbg_scripts):
        errors.append("codemagic.yaml ios-debug-ci missing test_report inside test script step")
except ImportError:
    print("SKIP_YAML")

# JSON check
json_files = sorted(str(p) for p in pathlib.Path("App/Resources").rglob("*.json"))
json_files.append("App/Resources/Localizable.xcstrings")
for rel in json_files:
    p = pathlib.Path(rel)
    if not p.exists():
        continue
    try:
        data = json.loads(p.read_text(encoding="utf-8"))
        if rel.endswith(".xcstrings"):
            if data.get("sourceLanguage") != "es":
                errors.append("Localizable.xcstrings sourceLanguage must be 'es'")
            if not isinstance(data.get("strings"), dict) or len(data["strings"]) == 0:
                errors.append("Localizable.xcstrings strings dict is empty")
    except Exception as exc:
        errors.append(f"Invalid JSON in {rel}: {exc}")

# Plist check
info_path = pathlib.Path("Config/Info.plist")
if info_path.exists():
    try:
        info = plistlib.loads(info_path.read_bytes())
        if "UIApplicationSceneManifest" not in info:
            errors.append("Config/Info.plist missing UIApplicationSceneManifest (mandatory on iOS 27)")
        if not info.get("NSPhotoLibraryUsageDescription"):
            errors.append("Config/Info.plist missing NSPhotoLibraryUsageDescription")
        if info.get("PHPhotoLibraryPreventAutomaticLimitedAccessAlert") is not True:
            errors.append("Config/Info.plist PHPhotoLibraryPreventAutomaticLimitedAccessAlert must be true")
        if "UIDesignRequiresCompatibility" in info:
            errors.append("Config/Info.plist must not include ignored UIDesignRequiresCompatibility")
    except Exception as exc:
        errors.append(f"Invalid plist Config/Info.plist: {exc}")

export_path = pathlib.Path("ExportOptions.plist")
if export_path.exists():
    try:
        exp = plistlib.loads(export_path.read_bytes())
        if exp.get("method") != "app-store-connect":
            errors.append(f"ExportOptions.plist method should be app-store-connect, got {exp.get('method')}")
    except Exception as exc:
        errors.append(f"Invalid plist ExportOptions.plist: {exc}")

# PNG check (exact IHDR inspection: 1024x1024, color_type=2 RGB, no alpha)
icon_path = pathlib.Path("App/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png")
if icon_path.exists():
    raw = icon_path.read_bytes()
    if len(raw) < 29 or raw[:8] != b"\x89PNG\r\n\x1a\n" or raw[12:16] != b"IHDR":
        errors.append("AppIcon-1024.png is not a valid PNG file")
    else:
        width, height, bit_depth, color_type = struct.unpack(">IIBB", raw[16:26])
        if (width, height) != (1024, 1024):
            errors.append(f"AppIcon-1024.png dimensions must be 1024x1024, got {width}x{height}")
        if color_type != 2:
            errors.append(f"AppIcon-1024.png must be opaque RGB (color_type=2, no alpha), got {color_type}")
        if bit_depth != 8:
            errors.append(f"AppIcon-1024.png expected 8-bit depth, got {bit_depth}")

if errors:
    for e in errors:
        print(f"ERR:{e}")
    sys.exit(1)
print("OK")
'@
    $PyOut = $PyCode | & $PythonCmd.Source -
    $PyExit = $LASTEXITCODE
    if ($PyOut -contains "SKIP_YAML") {
        Report-Skip "PyYAML not installed; YAML syntax check skipped (install via: pip install pyyaml)"
    } elseif ($PyExit -eq 0) {
        Report-Pass "YAML (project.yml, codemagic.yaml, workflows) validated"
    }
    if ($PyExit -eq 0) {
        Report-Pass "JSON catalogs, Config/Info.plist, ExportOptions.plist, and AppIcon-1024.png (1024x1024 RGB, no alpha) validated"
    } else {
        foreach ($Line in $PyOut) {
            if ($Line -like "ERR:*") {
                Report-Fail ($Line.Substring(4))
            }
        }
    }
} else {
    Report-Skip "Python not found; YAML/JSON/Plist/PNG deep checks skipped"
}

# 5. Optional SwiftPM core test run on Windows
$SwiftCmd = Get-Command swift -ErrorAction SilentlyContinue
if ($SwiftCmd -and (Test-Path "Packages/PesoFotosCore/Package.swift")) {
    Write-Host "Running swift test for PesoFotosCore..."
    & $SwiftCmd.Source test --package-path Packages/PesoFotosCore
    if ($LASTEXITCODE -eq 0) {
        Report-Pass "swift test --package-path Packages/PesoFotosCore passed"
    } else {
        Report-Fail "swift test --package-path Packages/PesoFotosCore failed"
    }
} elseif (-not $SwiftCmd) {
    Report-Skip "swift toolchain not installed on this Windows host (PesoFotosCore tests run in GitHub Actions core-swiftpm.yml)"
} else {
    Report-Skip "Packages/PesoFotosCore/Package.swift not present yet"
}

Write-Host ""
if ($Failures.Count -gt 0) {
    Write-Host "Validation FAILED with $($Failures.Count) error(s)." -ForegroundColor Red
    exit 1
}
Write-Host "Validation completed with 0 errors." -ForegroundColor Green
exit 0
