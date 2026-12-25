param(
    [string]$Version = '',
    [string]$Flutter = 'F:\dev\flutter\bin\flutter.bat',
    [string]$Python = 'D:\AI\python310\python.exe',
    [string]$AndroidSdk = 'F:\dev\android-sdk',
    [string]$Java = 'F:\dev\jdk17',
    [string]$GradleUserHome = 'F:\dev\.gradle',
    [string]$Inno = 'F:\dev\inno\app\ISCC.exe',
    [string]$SharedReleaseDir = '',
    [switch]$ThreePlatforms,
    [switch]$WindowsOnly
)
if ($WindowsOnly -and $ThreePlatforms) { throw "Choose one release mode." }
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
# Windows PowerShell 5.1 turns redirected native stderr into a terminating
# NativeCommandError under EAP=Stop. Run native tools with EAP=Continue so their
# output can be captured, then fail explicitly on a non-zero exit code.
function Invoke-Native([scriptblock]$Command) {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & $Command } finally { $ErrorActionPreference = $previous }
    if ($LASTEXITCODE -ne 0) { throw "Native command failed with exit code $LASTEXITCODE" }
}

# Replace one installer without republishing packages from other platforms.
function Publish-WindowsInstaller([string]$Source, [string]$Directory, [string]$Name, [switch]$Archive) {
    New-Item -ItemType Directory -Force -Path $Directory | Out-Null
    $target = Join-Path $Directory $Name
    $manifest = Join-Path $Directory 'SHA256SUMS.txt'
    $remaining = if (Test-Path -LiteralPath $manifest) {
        foreach ($line in (Get-Content -LiteralPath $manifest)) {
            if ($line -notmatch '^([a-f0-9]{64})  ([\w.-]+)$') { throw 'Invalid SHA256SUMS entry' }
            $expected, $file = $Matches[1], $Matches[2]
            if ($file -eq $Name) { continue }
            if ((Get-FileHash -LiteralPath (Join-Path $Directory $file)).Hash -ne $expected) {
                throw "Unexpected checksum for $file"
            }
            $line
        }
    }
    $hash = (Get-FileHash -LiteralPath $Source).Hash
    $tmp = "$target.$([guid]::NewGuid()).tmp"
    Copy-Item -LiteralPath $Source -Destination $tmp
    if ((Get-FileHash -LiteralPath $tmp).Hash -ne $hash) { throw 'Corrupt installer copy' }
    if (Test-Path -LiteralPath $target) {
        $backup = [NullString]::Value
        if ($Archive) {
            $folder = Join-Path $Directory ("旧版\" + (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
            New-Item -ItemType Directory -Path $folder | Out-Null
            $backup = Join-Path $folder $Name
        }
        [IO.File]::Replace($tmp, $target, $backup)
    } else {
        [IO.File]::Move($tmp, $target)
    }
    @($remaining; "$hash  $Name") | Set-Content -LiteralPath "$manifest.tmp" -Encoding ascii
    if (Test-Path -LiteralPath $manifest) {
        [IO.File]::Replace("$manifest.tmp", $manifest, [NullString]::Value)
    } else {
        [IO.File]::Move("$manifest.tmp", $manifest)
    }
}

$rawProjectRoot = Split-Path -Parent $PSScriptRoot
$substDrive = $null
$projectRoot = $rawProjectRoot
if ($rawProjectRoot -match '\s') {
    $parentDir = Split-Path -Parent $rawProjectRoot
    $leafName = Split-Path -Leaf $rawProjectRoot
    # Map the parent folder when the project folder name itself has no spaces so
    # Gradle/Flutter never sits directly at a drive root (where File.getParentFile() is null).
    $substTarget = if ($parentDir -and ($leafName -notmatch '\s')) { $parentDir } else { $rawProjectRoot }
    $normTarget = $substTarget.TrimEnd('\').ToLowerInvariant()

    # Prefer reusing an existing persistent virtual drive (e.g. W: mounted by pure-env.ps1)
    # so Flutter's outputs.json never sees drive-letter drift (W: vs Z:) and deletes freshly built assets.
    $existingSubst = & subst 2>$null
    foreach ($line in $existingSubst) {
        if ($line -match '^([A-Z]:)\\:\s*=>\s*(.+)$') {
            $drv = $Matches[1]
            $mappedTo = $Matches[2].Trim().TrimEnd('\').ToLowerInvariant()
            if ($mappedTo -eq $normTarget) {
                $mappedRoot = if ($substTarget -eq $parentDir) { Join-Path "$drv\" $leafName } else { "$drv\" }
                if (Test-Path -LiteralPath (Join-Path $mappedRoot 'app') -PathType Container) {
                    $projectRoot = $mappedRoot
                    break
                }
            }
        }
    }

    if ($projectRoot -eq $rawProjectRoot) {
        $candidates = @('W:') + (90..72 | ForEach-Object { "$([char]$_):" } | Where-Object { $_ -ne 'W:' })
        foreach ($candidate in $candidates) {
            if (-not (Test-Path -LiteralPath "$candidate\")) {
                & subst $candidate $substTarget | Out-Null
                $mappedRoot = if ($substTarget -eq $parentDir) { Join-Path "$candidate\" $leafName } else { "$candidate\" }
                if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath (Join-Path $mappedRoot 'app') -PathType Container)) {
                    $substDrive = $candidate
                    $projectRoot = $mappedRoot
                    break
                }
            }
        }
    }
    if ($projectRoot -eq $rawProjectRoot) {
        try {
            $fso = New-Object -ComObject Scripting.FileSystemObject
            $shortRoot = $fso.GetFolder($rawProjectRoot).ShortPath
            if ($shortRoot -and (Test-Path -LiteralPath $shortRoot -PathType Container)) {
                $projectRoot = $shortRoot
            }
        } catch {}
    }
}

function Clear-StaleFlutterAndroidReleaseCache([string]$RootPath) {
    # Guard against PN-BUG-001: if Flutter's .last_build_id points to an outputs.json
    # created under a different subst drive letter (e.g. Z: vs W:), Flutter's stale-output
    # sweeper treats freshly built flutter_assets / native_assets as stale and deletes them.
    $flutterRelDir = Join-Path $RootPath 'app\build\app\intermediates\flutter\release'
    $lastBuildIdFile = Join-Path $flutterRelDir '.last_build_id'
    $currentDrive = ([System.IO.Path]::GetPathRoot($RootPath)).TrimEnd('\').ToLowerInvariant()
    $mustClean = $false
    if (Test-Path -LiteralPath $lastBuildIdFile -PathType Leaf) {
        $buildId = (Get-Content -LiteralPath $lastBuildIdFile -Raw -Encoding utf8).Trim()
        $outputsJson = Join-Path $RootPath "app\.dart_tool\flutter_build\$buildId\outputs.json"
        if (-not (Test-Path -LiteralPath $outputsJson -PathType Leaf)) {
            $mustClean = $true
        } else {
            $rawOutputs = Get-Content -LiteralPath $outputsJson -Raw -Encoding utf8
            if ($rawOutputs -match '([A-Za-z]:)\\\\PureNote\\\\') {
                $cachedDrive = $Matches[1].ToLowerInvariant()
                if ($cachedDrive -ne $currentDrive) {
                    $mustClean = $true
                }
            }
        }
    }
    $mergedAssets = Join-Path $RootPath 'app\build\app\intermediates\assets\release'
    $matIcon = Join-Path $flutterRelDir 'flutter_assets\fonts\MaterialIcons-Regular.otf'
    if ((Test-Path -LiteralPath $flutterRelDir -PathType Container) -and -not (Test-Path -LiteralPath $matIcon -PathType Leaf)) {
        $mustClean = $true
    }
    if ($mustClean) {
        if (Test-Path -LiteralPath $flutterRelDir) { Remove-Item -LiteralPath $flutterRelDir -Recurse -Force }
        if (Test-Path -LiteralPath $mergedAssets) { Remove-Item -LiteralPath $mergedAssets -Recurse -Force }
    }
}

function Clear-HooksRunnerMetadata([string]$RootPath) {
    $hooksRoot = Join-Path $RootPath 'app\.dart_tool\hooks_runner'
    if (Test-Path -LiteralPath $hooksRoot -PathType Container) {
        Get-ChildItem -LiteralPath $hooksRoot -Directory | Where-Object { $_.Name -ne 'shared' } | ForEach-Object {
            Remove-Item -LiteralPath $_.FullName -Recurse -Force
        }
    }
    $nativeYaml = Join-Path $RootPath 'app\.dart_tool\native_assets.yaml'
    $libDir = Join-Path $RootPath 'app\.dart_tool\lib'
    if ((Test-Path -LiteralPath $nativeYaml -PathType Leaf) -and (Test-Path -LiteralPath $libDir -PathType Container)) {
        $raw = Get-Content -LiteralPath $nativeYaml -Raw -Encoding utf8
        $escapedLib = $libDir.Replace('\', '\\')
        $updated = [regex]::Replace($raw, '"[^"]*\\\\\.dart_tool\\\\lib\\\\([^"\\]+)"', {
            param($m)
            $dllName = $m.Groups[1].Value
            if (Test-Path -LiteralPath (Join-Path $libDir $dllName) -PathType Leaf) {
                '"' + $escapedLib + '\\' + $dllName + '"'
            } else {
                $m.Value
            }
        })
        if ($updated -ne $raw) {
            Set-Content -LiteralPath $nativeYaml -Value $updated -Encoding utf8 -NoNewline
        }
    }
}

$guard = Join-Path $projectRoot 'tool\release_guard.py'
$env:JAVA_HOME = $Java
$env:ANDROID_HOME = $AndroidSdk
$env:ANDROID_SDK_ROOT = $AndroidSdk
$env:PATH = "$Java\bin;" + $env:PATH

# Clean stale Windows CMake cache when repository path moved, drive mapping changed,
# or CMake project name changed (e.g. legacy recording -> purenote).
$cmakeCache = Join-Path $projectRoot 'app\build\windows\x64\CMakeCache.txt'
if (Test-Path -LiteralPath $cmakeCache) {
    $cacheHomeLine = Select-String -LiteralPath $cmakeCache -Pattern '^CMAKE_HOME_DIRECTORY:INTERNAL=(.+)$' | Select-Object -First 1
    $cacheProjLine = Select-String -LiteralPath $cmakeCache -Pattern '^CMAKE_PROJECT_NAME:STATIC=(.+)$' | Select-Object -First 1
    $expectedWindowsDir = (Join-Path $projectRoot 'app\windows') -replace '\\', '/'
    $needsCleanWindows = $false
    if ($cacheHomeLine) {
        $cachedDir = ($cacheHomeLine.Matches[0].Groups[1].Value.Trim()) -replace '\\', '/'
        if ($cachedDir.ToLowerInvariant() -ne $expectedWindowsDir.ToLowerInvariant()) {
            $needsCleanWindows = $true
        }
    }
    if ($cacheProjLine -and ($cacheProjLine.Matches[0].Groups[1].Value.Trim().ToLowerInvariant() -ne 'purenote')) {
        $needsCleanWindows = $true
    }
    if ($needsCleanWindows) {
        Remove-Item -LiteralPath (Join-Path $projectRoot 'app\build\windows') -Recurse -Force
        $genCfg = Join-Path $projectRoot 'app\windows\flutter\ephemeral\generated_config.cmake'
        if (Test-Path -LiteralPath $genCfg) { Remove-Item -LiteralPath $genCfg -Force }
    }
}
Clear-HooksRunnerMetadata $projectRoot
Clear-StaleFlutterAndroidReleaseCache $projectRoot

# Forward local HTTP/HTTPS proxy to Gradle JVM when present, bypassing proxy for Aliyun mirror.
$proxyUrl = if ($env:HTTPS_PROXY) { $env:HTTPS_PROXY } elseif ($env:HTTP_PROXY) { $env:HTTP_PROXY } else { $null }
if ($proxyUrl) {
    try {
        $uri = [System.Uri]$proxyUrl
        $proxyFlags = "-Dhttp.proxyHost=$($uri.Host) -Dhttp.proxyPort=$($uri.Port) -Dhttps.proxyHost=$($uri.Host) -Dhttps.proxyPort=$($uri.Port) -Dhttp.nonProxyHosts=maven.aliyun.com"
        if ($env:GRADLE_OPTS) {
            if ($env:GRADLE_OPTS -notmatch 'https\.proxyHost') { $env:GRADLE_OPTS = "$($env:GRADLE_OPTS) $proxyFlags" }
        } else {
            $env:GRADLE_OPTS = $proxyFlags
        }
    } catch {}
}

# Default to bumping the patch version (last digit +1, e.g. 1.0.0 -> 1.0.1) on every release.
if ([string]::IsNullOrWhiteSpace($Version)) {
    $pubspecPath = Join-Path $projectRoot 'app\pubspec.yaml'
    $verMatch = Select-String -LiteralPath $pubspecPath -Pattern '^version:\s*([0-9]+)\.([0-9]+)\.([0-9]+)\+' | Select-Object -First 1
    if ($verMatch) {
        $maj = [int]$verMatch.Matches[0].Groups[1].Value
        $min = [int]$verMatch.Matches[0].Groups[2].Value
        $pat = [int]$verMatch.Matches[0].Groups[3].Value + 1
        $Version = "$maj.$min.$pat"
    } else {
        $Version = '1.0.1'
    }
}

Push-Location $projectRoot
$publish = $null
$previousInno = $env:PURENOTE_ISCC
$previousAbi = $env:RECORDING_ANDROID_ABI
$previousTemp = $env:TEMP
$previousTmp = $env:TMP
$previousGradleUserHome = $env:GRADLE_USER_HOME
try {
    if ([string]::IsNullOrWhiteSpace($env:GRADLE_USER_HOME) -and -not [string]::IsNullOrWhiteSpace($GradleUserHome) -and (Test-Path -LiteralPath $GradleUserHome -PathType Container)) {
        $env:GRADLE_USER_HOME = $GradleUserHome
    }
    # Keep this machine's build scratch off the system disk inside the F: workspace.
    $scratch = Join-Path $projectRoot '.tmp'
    if (-not (Test-Path -LiteralPath $scratch -PathType Container)) {
        New-Item -ItemType Directory -Force -Path $scratch | Out-Null
    }
    $env:TEMP = $scratch
    $env:TMP = $scratch
    if ($ThreePlatforms) {
        $linuxRepo = if ($rawProjectRoot -match '^[Ww]:\\') {
            $workspace = if ($env:PURE_SERIES_ROOT) { $env:PURE_SERIES_ROOT } else { 'F:\Pure series' }
            Join-Path $workspace $rawProjectRoot.Substring(3)
        } else {
            $rawProjectRoot
        }
        Invoke-Native { & wsl.exe -d Ubuntu --cd $linuxRepo --exec bash tool/build_linux.sh --check }
    }
    & $Python $guard contract
    # Allocate exactly once, before tests/builds. Never reuse a failed build number.
    $allocation = (& $Python $guard reserve $Version) | ConvertFrom-Json
    $publish = $allocation.directory
    if (Test-Path -LiteralPath $publish) { throw 'Refusing to overwrite an existing release directory' }
    New-Item -ItemType Directory -Path $publish | Out-Null
    $logs = Join-Path $publish 'evidence'
    New-Item -ItemType Directory -Path $logs | Out-Null
    $env:PURENOTE_ISCC = $Inno
    Invoke-Native { & $Python -m unittest discover -s tool -p 'test_*.py' *> (Join-Path $logs 'release-guard-test.log') }
    Push-Location app
    try {
        Push-Location editor_web
        try {
            Invoke-Native { & .\node_modules\.bin\esbuild.cmd src/editor.js --bundle --format=iife --minify --outfile=../assets/editor/editor.js *> (Join-Path $logs 'build-editor.log') }
            Copy-Item -LiteralPath 'index.html' -Destination '../assets/editor/index.html'
            Invoke-Native { & node run_tests.mjs *> (Join-Path $logs 'editor-tests.log') }
        } finally { Pop-Location }
        $workers = if ($WindowsOnly) { 4 } else { 1 }
        Invoke-Native { & $Flutter test --no-pub --reporter expanded --concurrency=$workers *> (Join-Path $logs 'flutter-test.log') }
        Invoke-Native { & $Flutter analyze --no-pub *> (Join-Path $logs 'flutter-analyze.log') }
        $debugSymbols = Join-Path $logs 'debug-symbols'
        New-Item -ItemType Directory -Force -Path $debugSymbols | Out-Null
        foreach ($staleAssets in @('build\flutter_assets', 'build\windows\x64\runner\Release\data\flutter_assets', 'build\windows\x64\runner\Release\recording.exe')) {
            if (Test-Path -LiteralPath $staleAssets) {
                Remove-Item -LiteralPath $staleAssets -Recurse -Force
            }
        }
        Invoke-Native { & $Flutter build windows --release --no-pub --split-debug-info="$(Join-Path $debugSymbols 'windows')" *> (Join-Path $logs 'build-windows.log') }
        # A clean build may omit the root copy required by the Windows payload guard.
        $windowsOutput = 'build\windows\x64\runner\Release'
        $nativeAssets = Join-Path $windowsOutput 'native_assets.json'
        if (-not (Test-Path -LiteralPath $nativeAssets)) {
            Copy-Item -LiteralPath (Join-Path $windowsOutput 'data\flutter_assets\NativeAssetsManifest.json') -Destination $nativeAssets
        }
        if (!$WindowsOnly) {
            Clear-StaleFlutterAndroidReleaseCache $projectRoot
            $env:RECORDING_ANDROID_ABI = 'arm64-v8a'
            Invoke-Native { & $Flutter build apk --release --no-pub --target-platform android-arm64 --split-debug-info="$(Join-Path $debugSymbols 'android-arm64')" *> (Join-Path $logs 'build-android-arm64.log') }
            Copy-Item -LiteralPath 'build\app\outputs\flutter-apk\app-release.apk' -Destination (Join-Path $publish 'PureNote-android-arm64.apk')
        }
    } finally { Pop-Location }
    $binary = Join-Path $projectRoot 'app\build\windows\x64\runner\Release'
    Invoke-Native { & $Python $guard payload $binary }
    if (!$WindowsOnly) {
        $apk = Join-Path $publish 'PureNote-android-arm64.apk'
        $buildTools = Join-Path $AndroidSdk 'build-tools\36.0.0'
        Invoke-Native { & $Python $guard apk $apk (Join-Path $buildTools 'apksigner.bat') (Join-Path $buildTools 'aapt.exe') (Join-Path $logs 'APK_IDENTITY.json') }
    }

    # 统一跨生态 L2 身份与严格暗病复核（完整保留原有 tool/release_guard.py 校验，不破坏既有流程）
    $seriesRoot = if ($env:PURE_SERIES_ROOT) { $env:PURE_SERIES_ROOT } else { 'F:\Pure series' }
    $seriesIdentityGuard = Join-Path $seriesRoot 'scripts\release_identity_guard.py'
    $seriesSlopGuard = Join-Path $seriesRoot 'scripts\slop_guard.py'
    if (Test-Path -LiteralPath $seriesSlopGuard) {
        Invoke-Native { & $Python $seriesSlopGuard --root $seriesRoot --project note --purenote-root $rawProjectRoot --strict-no-deferred *> (Join-Path $logs 'series-slop-strict.log') }
    }
    if (Test-Path -LiteralPath $seriesIdentityGuard) {
        if (!$WindowsOnly) {
            Invoke-Native { & $Python $seriesIdentityGuard verify-apk --root $seriesRoot --app note --apk $apk --require-strictly-greater-than-live *> (Join-Path $logs 'series-identity-arm64.log') }
        }
        Invoke-Native { & $Python $seriesIdentityGuard verify-payload --root $seriesRoot --app note --path $binary --repo-override $rawProjectRoot *> (Join-Path $logs 'series-identity-win.log') }
    }
    $distMap = [ordered]@{
        'PureNote-android-arm64.apk' = 'PureNote-android-arm64.apk'
        'PureNote-windows-setup.exe' = 'PureNote-windows-setup.exe'
    }
    if ($WindowsOnly) {
        $distMap.Remove('PureNote-android-arm64.apk')
    } elseif ($ThreePlatforms) {
        $linuxBuild = [string]$allocation.code
        Invoke-Native { & wsl.exe -d Ubuntu --cd $linuxRepo --exec bash tool/build_linux.sh $linuxBuild *> (Join-Path $logs 'build-linux.log') }
        $distMap['PureNote-linux-amd64.deb'] = 'PureNote-linux-amd64.deb'
    }
    Invoke-Native { & $Python tool/test_windows_installer.py --payload $binary -v *> (Join-Path $logs 'windows-upgrade.log') }
    Invoke-Native { & $Inno "/DBuildDir=$binary" "/DPublishDir=$publish" 'installer\Recording.iss' *> (Join-Path $logs 'build-installer.log') }
    $installer = Join-Path $publish 'PureNote-windows-setup.exe'
    $actual = (Get-Item -LiteralPath $installer).VersionInfo.FileVersionRaw
    if ($actual -ne [version]"$($allocation.version).$($allocation.code)") { throw 'Incorrect Windows build number' }
    $sums = $distMap.Keys | ForEach-Object {
        $hash = Get-FileHash -LiteralPath (Join-Path $publish $_) -Algorithm SHA256
        "$($hash.Hash)  $_"
    }
    $sums | Set-Content -LiteralPath (Join-Path $publish 'SHA256SUMS.txt') -Encoding ascii
    @{ status='candidate_not_accepted'; version=$allocation.version; version_code=$allocation.code; upgrade_acceptance='pending' } |
        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $publish 'RELEASE_STATUS.json') -Encoding utf8

    # Sync latest unversioned copies to project dist/ root
    $distRoot = Join-Path $projectRoot 'dist'
    $resolvedSharedRelease = if (-not [string]::IsNullOrWhiteSpace($SharedReleaseDir)) {
        $SharedReleaseDir
    } else {
        Join-Path (Split-Path -Parent $rawProjectRoot) 'Release\note'
    }
    if ($WindowsOnly) {
        Publish-WindowsInstaller $installer $distRoot 'PureNote-windows-setup.exe'
        Publish-WindowsInstaller $installer $resolvedSharedRelease 'PureNote-windows-x64-setup.exe' -Archive
        Write-Output "Windows candidate built: $publish"
        return
    }
    # Retire only old, named aliases. Versioned candidate directories stay intact.
    $retired = @('PureNote-android-universal.apk', 'PureNote-windows-portable.zip', 'PureNote-linux-amd64.deb')
    $backupDir = Join-Path $distRoot ("旧版\" + (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
    foreach ($name in $retired) {
        $aliasPath = Join-Path $distRoot $name
        if ($name -notin $distMap.Values -and (Test-Path -LiteralPath $aliasPath -PathType Leaf)) {
            New-Item -ItemType Directory -Force -Path $backupDir | Out-Null
            Move-Item -LiteralPath $aliasPath -Destination (Join-Path $backupDir $name)
        }
    }
    $distSums = foreach ($kv in $distMap.GetEnumerator()) {
        $src = Join-Path $publish $kv.Key
        $dst = Join-Path $distRoot $kv.Value
        Copy-Item -LiteralPath $src -Destination $dst -Force
        if ((Get-Item -LiteralPath $src).Length -ne (Get-Item -LiteralPath $dst).Length) {
            throw "Size mismatch when syncing $($kv.Value) to dist/"
        }
        $h = Get-FileHash -LiteralPath $dst -Algorithm SHA256
        "$($h.Hash)  $($kv.Value)"
    }
    $distSums | Set-Content -LiteralPath (Join-Path $distRoot 'SHA256SUMS.txt') -Encoding ascii

    # Archive previous packages into SharedReleaseDir\旧版\<timestamp> and publish latest unversioned packages
    if ($resolvedSharedRelease) {
        New-Item -ItemType Directory -Force -Path $resolvedSharedRelease | Out-Null
        $oldRoot = Join-Path $resolvedSharedRelease '旧版'
        New-Item -ItemType Directory -Force -Path $oldRoot | Out-Null

        $existingFiles = @(Get-ChildItem -LiteralPath $resolvedSharedRelease -File -ErrorAction SilentlyContinue)
        if ($existingFiles.Count -gt 0) {
            $latestOldTime = ($existingFiles | Sort-Object LastWriteTime -Descending | Select-Object -First 1).LastWriteTime
            $stamp = $latestOldTime.ToString('yyyyMMdd-HHmmss')
            $archiveDir = Join-Path $oldRoot $stamp
            $suffix = 2
            while (Test-Path -LiteralPath $archiveDir) {
                $archiveDir = Join-Path $oldRoot "$stamp-$suffix"
                $suffix++
            }
            New-Item -ItemType Directory -Force -Path $archiveDir | Out-Null
            foreach ($oldFile in $existingFiles) {
                Move-Item -LiteralPath $oldFile.FullName -Destination (Join-Path $archiveDir $oldFile.Name)
            }
            Write-Output "Archived $($existingFiles.Count) previous release file(s) to: $archiveDir"
        }

        $distMap['PureNote-windows-setup.exe'] = 'PureNote-windows-x64-setup.exe'
        $sharedSums = foreach ($kv in $distMap.GetEnumerator()) {
            $src = Join-Path $publish $kv.Key
            $dst = Join-Path $resolvedSharedRelease $kv.Value
            Copy-Item -LiteralPath $src -Destination $dst -Force
            if ((Get-Item -LiteralPath $src).Length -ne (Get-Item -LiteralPath $dst).Length) {
                throw "Size mismatch when publishing $($kv.Value) to $resolvedSharedRelease"
            }
            $h = Get-FileHash -LiteralPath $dst -Algorithm SHA256
            "$($h.Hash)  $($kv.Value)"
        }
        $sharedSums | Set-Content -LiteralPath (Join-Path $resolvedSharedRelease 'SHA256SUMS.txt') -Encoding ascii
        Write-Output "Published latest PureNote packages to: $resolvedSharedRelease"
    }

    $finalPublish = Join-Path $rawProjectRoot "dist\codex-$($allocation.version)-build$($allocation.code)"
    Write-Output "Candidate built: $finalPublish"
} catch {
    if ($publish -and (Test-Path -LiteralPath $publish)) {
        @{ status='failed_checks'; version=$allocation.version; version_code=$allocation.code;
           reason='检查或构建失败；编号保留，不可复用。详见 evidence 日志。' } |
            ConvertTo-Json | Set-Content -LiteralPath (Join-Path $publish 'RELEASE_STATUS.json') -Encoding utf8
    }
    throw
} finally {
    $env:PURENOTE_ISCC = $previousInno
    $env:RECORDING_ANDROID_ABI = $previousAbi
    $env:TEMP = $previousTemp
    $env:TMP = $previousTmp
    $env:GRADLE_USER_HOME = $previousGradleUserHome
    Pop-Location
    if ($substDrive) {
        Clear-HooksRunnerMetadata $rawProjectRoot
        & subst $substDrive /D | Out-Null
    }
}
