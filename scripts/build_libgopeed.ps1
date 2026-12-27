[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("windows-amd64", "windows-arm64")]
    [string]$Target,

    [string]$OutputPath = "",

    [string]$ReleaseDir = "",

    [switch]$CopyMinGwRuntimeOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot = Split-Path -Parent $ScriptDir
$PinFile = Join-Path $RepoRoot "native\gopeed\PIN"

if (-not (Test-Path -LiteralPath $PinFile -PathType Leaf)) {
    throw "Missing pin file: $PinFile"
}

$Pin = @{}
foreach ($line in Get-Content -LiteralPath $PinFile) {
    $trimmed = $line.Trim()
    if ([string]::IsNullOrWhiteSpace($trimmed) -or $trimmed.StartsWith("#")) {
        continue
    }
    $parts = $trimmed.Split("=", 2)
    if ($parts.Length -eq 2) {
        $Pin[$parts[0].Trim()] = $parts[1].Trim()
    }
}

$GopeedRepo = $Pin["GOPEED_REPO"]
$GopeedCommit = $Pin["GOPEED_COMMIT"]
$GopeedVersion = $Pin["GOPEED_VERSION"]

if (-not $GopeedRepo -or -not $GopeedCommit -or -not $GopeedVersion) {
    throw "Incomplete pin file: $PinFile"
}

function Copy-MinGwRuntimeDlls {
    param(
        [Parameter(Mandatory = $true)][string]$TargetName,
        [Parameter(Mandatory = $true)][string]$DestinationDir
    )

    if (-not (Test-Path -LiteralPath $DestinationDir -PathType Container)) {
        throw "Release directory does not exist: $DestinationDir"
    }

    if ($TargetName -eq "windows-amd64") {
        $goCc = [string](& go env CC)
        if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($goCc)) {
            throw "Failed to determine Go C compiler via 'go env CC'."
        }
        $cc = (Get-Command -Name $goCc.Trim() -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
        foreach ($dll in @("libstdc++-6.dll", "libgcc_s_seh-1.dll", "libwinpthread-1.dll")) {
            $runtimePath = [string](& $cc "-print-file-name=$dll")
            if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($runtimePath)) {
                throw "Failed to locate $dll using $cc"
            }
            $runtimePath = $runtimePath.Trim()
            # Some MinGW distributions keep runtime DLLs beside gcc.exe.
            if ($runtimePath -eq $dll) {
                $runtimePath = Join-Path (Split-Path -Parent $cc) $dll
            }
            if (-not (Test-Path -LiteralPath $runtimePath -PathType Leaf)) {
                throw "MinGW runtime $dll was not found by $cc (reported path: $runtimePath)"
            }
            Write-Host "Copying MinGW runtime: $runtimePath"
            Copy-Item -LiteralPath $runtimePath -Destination $DestinationDir -Force
        }
    } else {
        if ([string]::IsNullOrWhiteSpace($env:CLANGARM64_ROOT)) {
            throw "CLANGARM64_ROOT must be set to copy ARM64 MinGW runtime DLLs."
        }
        $mingwBin = Join-Path $env:CLANGARM64_ROOT "aarch64-w64-mingw32\bin"
        foreach ($dll in @("libc++.dll", "libunwind.dll", "libwinpthread-1.dll")) {
            $runtimePath = Join-Path $mingwBin $dll
            if (-not (Test-Path -LiteralPath $runtimePath -PathType Leaf)) {
                throw "ARM64 MinGW runtime $dll not found at: $runtimePath"
            }
            Write-Host "Copying ARM64 MinGW runtime: $runtimePath"
            Copy-Item -LiteralPath $runtimePath -Destination $DestinationDir -Force
        }
    }
}

if ($CopyMinGwRuntimeOnly) {
    if ([string]::IsNullOrWhiteSpace($ReleaseDir)) {
        throw "-ReleaseDir is required when -CopyMinGwRuntimeOnly is specified."
    }
    Copy-MinGwRuntimeDlls -TargetName $Target -DestinationDir $ReleaseDir
    exit 0
}

if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    if (-not [string]::IsNullOrWhiteSpace($env:GOPEED_OUTPUT)) {
        $OutputPath = $env:GOPEED_OUTPUT
    } else {
        $OutputPath = Join-Path $RepoRoot "windows\libgopeed.dll"
    }
}

$OutputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
$OutputDir = Split-Path -Parent $OutputPath
if (-not (Test-Path -LiteralPath $OutputDir)) {
    New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
}

$GoArch = if ($Target -eq "windows-arm64") { "arm64" } else { "amd64" }
Write-Host "Using Go: $(& go version)"
if ($LASTEXITCODE -ne 0) {
    throw "Go toolchain not found. Install Go $($Pin['GO_VERSION'])."
}

if (-not [string]::IsNullOrWhiteSpace($env:GOPEED_SRC_DIR)) {
    $SrcDir = $env:GOPEED_SRC_DIR
    if (-not (Test-Path -LiteralPath $SrcDir -PathType Container)) {
        throw "GOPEED_SRC_DIR does not exist: $SrcDir"
    }
    if (Test-Path -LiteralPath (Join-Path $SrcDir ".git")) {
        $actualCommit = ([string](& git -C $SrcDir rev-parse HEAD)).Trim()
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to read HEAD commit in $SrcDir"
        }
        if ($actualCommit -ne $GopeedCommit) {
            if ($env:GOPEED_ALLOW_COMMIT_MISMATCH -eq "1") {
                Write-Warning "GOPEED_SRC_DIR commit ($actualCommit) differs from pinned ($GopeedCommit)."
            } else {
                throw "GOPEED_SRC_DIR commit ($actualCommit) does not match pinned ($GopeedCommit). Set GOPEED_ALLOW_COMMIT_MISMATCH=1 to override."
            }
        }
    } else {
        Write-Warning "GOPEED_SRC_DIR ($SrcDir) is not a git repo; skipping commit verification."
    }
    Write-Host "Reusing Gopeed source directory: $SrcDir"
} else {
    $SrcDir = if (-not [string]::IsNullOrWhiteSpace($env:GOPEED_CACHE_DIR)) {
        $env:GOPEED_CACHE_DIR
    } else {
        Join-Path $RepoRoot "build\gopeed-src"
    }
    $needFetch = $true
    if (Test-Path -LiteralPath (Join-Path $SrcDir ".git")) {
        $currentCommit = ([string](& git -C $SrcDir rev-parse HEAD 2>$null)).Trim()
        if ($LASTEXITCODE -eq 0 -and $currentCommit -eq $GopeedCommit) {
            $needFetch = $false
            Write-Host "Using cached Gopeed checkout at ${GopeedCommit}: $SrcDir"
        }
    }
    if ($needFetch) {
        Write-Host "Fetching $GopeedRepo at $GopeedCommit into $SrcDir"
        if (-not (Test-Path -LiteralPath $SrcDir)) {
            New-Item -ItemType Directory -Path $SrcDir -Force | Out-Null
        }
        if (-not (Test-Path -LiteralPath (Join-Path $SrcDir ".git"))) {
            & git init -q $SrcDir
            if ($LASTEXITCODE -ne 0) { throw "git init failed" }
        }
        $remotes = @(& git -C $SrcDir remote)
        if ($LASTEXITCODE -ne 0) { throw "git remote failed" }
        if ($remotes -contains "origin") {
            & git -C $SrcDir remote set-url origin $GopeedRepo
        } else {
            & git -C $SrcDir remote add origin $GopeedRepo
        }
        if ($LASTEXITCODE -ne 0) { throw "git remote configuration failed" }
        & git -C $SrcDir fetch --depth 1 origin $GopeedCommit
        if ($LASTEXITCODE -ne 0) { throw "git fetch failed" }
        & git -C $SrcDir checkout -q --detach FETCH_HEAD
        if ($LASTEXITCODE -ne 0) { throw "git checkout failed" }
    }
}

$SlimDir = Join-Path $RepoRoot "native\gopeed\slim"
if (-not (Test-Path -LiteralPath $SlimDir -PathType Container)) {
    throw "Missing slim overlay directory: $SlimDir"
}

$SlimPackages = @(
    "pkg\base",
    "pkg\util",
    "pkg\protocol\http",
    "internal\controller",
    "internal\fetcher",
    "internal\githubmirror",
    "internal\httpclient",
    "internal\logger",
    "internal\production",
    "internal\tempfiles",
    "internal\protocol\http",
    "internal\protocol\hls"
)

$BuildDir = Join-Path ([System.IO.Path]::GetTempPath()) ("gopeed-slim-" + [System.Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $BuildDir -Force | Out-Null
try {
    Write-Host "Assembling slim Gopeed workspace (HTTP + HLS only) in $BuildDir"
    foreach ($pkg in $SlimPackages) {
        $srcPkg = Join-Path $SrcDir $pkg
        $dstPkg = Join-Path $BuildDir $pkg
        $dstParent = Split-Path -Parent $dstPkg
        if (-not (Test-Path -LiteralPath $dstParent)) {
            New-Item -ItemType Directory -Path $dstParent -Force | Out-Null
        }
        Copy-Item -LiteralPath $srcPkg -Destination $dstPkg -Recurse -Force
        Get-ChildItem -LiteralPath $dstPkg -Recurse -File -Filter "*_test.go" | Remove-Item -Force
    }
    Copy-Item -Path (Join-Path $SlimDir "*") -Destination $BuildDir -Recurse -Force

    Write-Host "Building libgopeed ($Target) -> $OutputPath"
    Push-Location $BuildDir
    try {
        $prevCgo = $env:CGO_ENABLED
        $prevGoOs = $env:GOOS
        $prevGoArch = $env:GOARCH
        $env:CGO_ENABLED = "1"
        $env:GOOS = "windows"
        $env:GOARCH = $GoArch
        try {
            & go build `
                -tags nosqlite `
                "-ldflags=-w -s -X github.com/GopeedLab/gopeed/pkg/base.Version=$GopeedVersion" `
                -buildmode=c-shared `
                -o $OutputPath `
                github.com/GopeedLab/gopeed/bind/desktop
            if ($LASTEXITCODE -ne 0) {
                throw "go build failed with exit code $LASTEXITCODE"
            }
        } finally {
            $env:CGO_ENABLED = $prevCgo
            $env:GOOS = $prevGoOs
            $env:GOARCH = $prevGoArch
        }
    } finally {
        Pop-Location
    }
} finally {
    if (Test-Path -LiteralPath $BuildDir) {
        Remove-Item -LiteralPath $BuildDir -Recurse -Force
    }
}

if (-not (Test-Path -LiteralPath $OutputPath -PathType Leaf)) {
    throw "Expected output was not created: $OutputPath"
}

$sizeMB = [math]::Round((Get-Item -LiteralPath $OutputPath).Length / 1MB, 2)
Write-Host "Built $OutputPath ($sizeMB MB)"

if (-not [string]::IsNullOrWhiteSpace($ReleaseDir)) {
    Copy-MinGwRuntimeDlls -TargetName $Target -DestinationDir $ReleaseDir
}
