param(
    [string]$GoBin = 'F:\dev\go\bin\go.exe',
    [string]$NdkRoot = 'F:\dev\android-sdk\ndk\28.2.13676358',
    [string]$ZigBin = '',
    [string]$OutDir = '',
    [switch]$SkipWindows,
    [switch]$SkipAndroid
)
$ErrorActionPreference = 'Stop'

$scriptDir = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($OutDir)) {
    $OutDir = Join-Path $scriptDir 'prebuilt'
}
New-Item -ItemType Directory -Path (Join-Path $OutDir 'windows-x64') -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $OutDir 'android-arm64-v8a') -Force | Out-Null

$env:GOPATH = 'F:\dev\go-cache\gopath'
$env:GOMODCACHE = 'F:\dev\go-cache\pkg\mod'
$env:GOCACHE = 'F:\dev\go-cache\build'
$env:GOPROXY = 'https://goproxy.cn,https://proxy.golang.org,direct'
$env:PATH = "$(Split-Path -Parent $GoBin);$env:PATH"

# Omit unused daemon/CLI/enterprise Tailscale subsystems while keeping core
# userspace tsnet (netstack, DERP, DNS, baked roots, proxy, NAT traversal, TCP Dial/Listen).
$tsOmitTags = @(
    'ts_omit_ace',
    'ts_omit_acme',
    'ts_omit_advertiseexitnode',
    'ts_omit_advertiseroutes',
    'ts_omit_androidbin',
    'ts_omit_appconnectors',
    'ts_omit_aws',
    'ts_omit_bird',
    'ts_omit_c2n',
    'ts_omit_captiveportal',
    'ts_omit_capture',
    'ts_omit_cliconndiag',
    'ts_omit_clientmetrics',
    'ts_omit_clientupdate',
    'ts_omit_cloud',
    'ts_omit_colorable',
    'ts_omit_completion',
    'ts_omit_completion_scripts',
    'ts_omit_dbus',
    'ts_omit_debug',
    'ts_omit_debugeventbus',
    'ts_omit_debugportmapper',
    'ts_omit_desktop_sessions',
    'ts_omit_doctor',
    'ts_omit_drive',
    'ts_omit_exitnodehealth',
    'ts_omit_favorites',
    'ts_omit_flashappliance',
    'ts_omit_hujsonconf',
    'ts_omit_identityfederation',
    'ts_omit_iptables',
    'ts_omit_kube',
    'ts_omit_linkspeed',
    'ts_omit_linuxdnsfight',
    'ts_omit_logtail',
    'ts_omit_netlog',
    'ts_omit_networkmanager',
    'ts_omit_oauthkey',
    'ts_omit_osrouter',
    'ts_omit_outboundproxy',
    'ts_omit_peerapiclient',
    'ts_omit_peerapiserver',
    'ts_omit_portlist',
    'ts_omit_posture',
    'ts_omit_qrcodes',
    'ts_omit_relayserver',
    'ts_omit_remoteconfig',
    'ts_omit_resolved',
    'ts_omit_routecheck',
    'ts_omit_runtimemetrics',
    'ts_omit_sdnotify',
    'ts_omit_serve',
    'ts_omit_serviceclientprefs',
    'ts_omit_ssh',
    'ts_omit_synology',
    'ts_omit_syslog',
    'ts_omit_syspolicy',
    'ts_omit_systray',
    'ts_omit_taildrop',
    'ts_omit_tailnetlock',
    'ts_omit_tap',
    'ts_omit_tpm',
    'ts_omit_unixsocketidentity',
    'ts_omit_useexitnode',
    'ts_omit_usermetrics',
    'ts_omit_useroutes',
    'ts_omit_wakeonlan',
    'ts_omit_webbrowser',
    'ts_omit_webclient'
) -join ','

function Resolve-ZigBin {
    param([string]$Requested)
    if (-not [string]::IsNullOrWhiteSpace($Requested) -and (Test-Path -LiteralPath $Requested)) {
        return $Requested
    }
    $candidates = @(
        'F:\dev\zig\zig.exe',
        (Get-ChildItem 'F:\dev\zig' -Recurse -Filter 'zig.exe' -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName),
        (Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages" -Recurse -Filter 'zig.exe' -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName),
        (Get-Command zig -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source)
    )
    foreach ($c in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace($c) -and (Test-Path -LiteralPath $c)) {
            return $c
        }
    }
    return ''
}

Push-Location $scriptDir
try {
    Write-Output '[1/3] Running Go unit tests (CGO_ENABLED=0)...'
    $env:CGO_ENABLED = '0'
    & $GoBin test -tags "$tsOmitTags" -v ./...
    if ($LASTEXITCODE -ne 0) { throw "go test failed ($LASTEXITCODE)" }

    if (-not $SkipWindows) {
        Write-Output '[2/3] Building Windows x64 tsnet_bridge.dll...'
        $zig = Resolve-ZigBin $ZigBin
        $gcc = Get-Command gcc -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source
        $prevCC = $env:CC
        $prevCXX = $env:CXX
        try {
            if (-not [string]::IsNullOrWhiteSpace($zig)) {
                $env:CC = "$zig cc -target x86_64-windows-gnu"
            } elseif (-not [string]::IsNullOrWhiteSpace($gcc)) {
                $env:CC = $gcc
            } else {
                throw 'No Windows CGO C compiler found (install zig or MinGW-w64 gcc).'
            }
            $env:CGO_ENABLED = '1'
            $env:GOOS = 'windows'
            $env:GOARCH = 'amd64'
            $winOut = Join-Path $OutDir 'windows-x64\tsnet_bridge.dll'
            & $GoBin build -buildmode=c-shared -trimpath -tags "$tsOmitTags" -ldflags="-s -w" -o $winOut .
            if ($LASTEXITCODE -ne 0) { throw "Windows tsnet_bridge.dll build failed ($LASTEXITCODE)" }
            Write-Output "Built: $winOut ($((Get-Item $winOut).Length) bytes)"
        } finally {
            $env:CC = $prevCC
            $env:CXX = $prevCXX
        }
    }

    if (-not $SkipAndroid) {
        Write-Output '[3/3] Building Android arm64-v8a libtsnet_bridge.so...'
        $ndkClang = Join-Path $NdkRoot 'toolchains\llvm\prebuilt\windows-x86_64\bin\aarch64-linux-android24-clang.cmd'
        if (-not (Test-Path -LiteralPath $ndkClang)) {
            throw "Android NDK clang not found at $ndkClang"
        }
        $prevCC = $env:CC
        $prevCgoLd = $env:CGO_LDFLAGS
        try {
            $env:CGO_ENABLED = '1'
            $env:GOOS = 'android'
            $env:GOARCH = 'arm64'
            $env:CC = $ndkClang
            # 16KB page-size alignment for Android 15+ compatibility
            $env:CGO_LDFLAGS = '-Wl,-z,max-page-size=16384'
            $andOut = Join-Path $OutDir 'android-arm64-v8a\libtsnet_bridge.so'
            & $GoBin build -buildmode=c-shared -trimpath -tags "$tsOmitTags" -ldflags="-s -w" -o $andOut .
            if ($LASTEXITCODE -ne 0) { throw "Android libtsnet_bridge.so build failed ($LASTEXITCODE)" }
            Write-Output "Built: $andOut ($((Get-Item $andOut).Length) bytes)"
            $jniCopy = Join-Path (Split-Path -Parent (Split-Path -Parent $scriptDir)) 'app\android\app\src\main\jniLibs\arm64-v8a\libtsnet_bridge.so'
            if (Test-Path -LiteralPath (Split-Path -Parent $jniCopy)) {
                Copy-Item -LiteralPath $andOut -Destination $jniCopy -Force
                Write-Output "Synced Android jniLibs copy: $jniCopy"
            }
        } finally {
            $env:CC = $prevCC
            $env:CGO_LDFLAGS = $prevCgoLd
        }
    }
} finally {
    Pop-Location
}
