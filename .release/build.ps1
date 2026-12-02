<#
.SYNOPSIS
  Windows-native build/verify script for LoopWorker. No bash, no GNU coreutils,
  no make required -- this is the path a Windows customer (or CI on
  windows-latest) uses. It is the PowerShell equivalent of the Makefile and,
  critically, it writes `bin\loopworker.exe` (the Makefile previously produced a
  suffix-less `bin\loopworker` on Windows, which cmd/PowerShell cannot execute).

.DESCRIPTION
  Tasks: build | test | test-short | fast | race | fmt | cover | gate | vet |
         lint | vuln | smoke | docker | release | clean | all | hooks | fix |
         canvas-sync | version
  Tool availability is probed, never assumed: if golangci-lint / govulncheck /
  goreleaser / docker are missing the task reports SKIP (exit code stays 0) for
  optional tools, and FAILS for required ones (go, git).

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .release\build.ps1
  pwsh .release/build.ps1 -Task all -CoverageMin 80
#>
[CmdletBinding()]
param(
    [ValidateSet('build','test','test-short','fast','race','fmt','vet','lint','vuln','cover','gate',
                 'smoke','docker','release','clean','all','hooks','fix','canvas-sync','version')]
    [string]$Task = 'build',

    # Only the shippable binary by default; -AllClis also builds the dev CLIs
    # that are deliberately NOT part of the release bundle (SCOPE-PROPOSAL.md).
    [switch]$AllClis,

    [string]$Version = '',
    [string]$CoverageMin = '80',
    [string]$CoveragePackageMin = '60',
    [string]$ShippedPackages = './cmd/loopworker,./cmd/loopctl',
    [string]$ImageTag = 'loopworker:dev'
)

$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $RepoRoot

$Product  = 'loopworker'
$DevClis  = @('loopctl')
$BinDir   = Join-Path $RepoRoot 'bin'

function Write-Step([string]$m) { Write-Host "==> $m" -ForegroundColor Cyan }
function Write-Ok([string]$m)    { Write-Host "    OK  $m" -ForegroundColor Green }
function Write-Skip([string]$m)  { Write-Host "    SKIP $m" -ForegroundColor Yellow }

function Get-Tool([string]$name) {
    $c = Get-Command $name -ErrorAction SilentlyContinue
    if ($c) { return $c.Source } else { return $null }
}

function Require-Tool([string]$name) {
    $p = Get-Tool $name
    if (-not $p) { throw "$name not found in PATH -- install it (Go: https://go.dev/dl/)" }
    return $p
}

# ---------------------------------------------------------------- metadata --
$go = Require-Tool 'go'

$gitPath = Get-Tool 'git'
if ($Version -eq '') {
    # Falls back to the in-tree beta version when no tag exists yet; keep in sync
    # with version/version.go and the Makefile VERSION fallback.
    $beta = '0.1.0-beta'
    if ($gitPath) {
        $Version = (& $gitPath describe --tags --always --dirty 2>$null)
        if (-not $Version) { $Version = $beta }
    } else { $Version = $beta }
}
$GitCommit = 'unknown'
$BuildDate = 'unknown'
if ($gitPath) {
    $GitCommit = (& $gitPath rev-parse --short HEAD 2>$null)
    if (-not $GitCommit) { $GitCommit = 'unknown' }
    $BuildDate = (& $gitPath log -1 --format=%cI 2>$null)
    if (-not $BuildDate) { $BuildDate = 'unknown' }
}

# Import path of the version package must equal "<module>/version" from go.mod.
$Module = 'loopworker'
$goMod = Join-Path $RepoRoot 'go.mod'
if (Test-Path $goMod) {
    $m = Select-String -Path $goMod -Pattern '^module\s+(\S+)' | Select-Object -First 1
    if ($m) { $Module = $m.Matches[0].Groups[1].Value }
}

$ldflags = @(
    '-s','-w',
    "-X=$Module/version.Version=$Version",
    "-X=$Module/version.GitCommit=$GitCommit",
    "-X=$Module/version.BuildDate=$BuildDate"
)

$Targets = @($Product)
if ($AllClis) { $Targets += $DevClis }

# --- tool versions -----------------------------------------------------------
# CI installs pinned tool versions (.github/workflows/ci.yml); this script runs
# whatever is in PATH, because it has to work on a machine that has never seen
# CI. Those are then not the same check, and "it passed on my machine" stops
# being evidence - a scanner three versions behind misses advisories silently
# rather than reporting them. So the version actually used is compared against
# the CI pin and a mismatch is reported.
#
# The comparison is offline: `go version -m` reads the binary's own build info,
# so it cannot fail for want of a network, which is the other way a version
# check degrades into silence.
$CiPins = @{}
function Read-CiToolPins {
    $ci = Join-Path $RepoRoot '.github\workflows\ci.yml'
    if (-not (Test-Path $ci)) { return }
    foreach ($l in [System.IO.File]::ReadAllLines($ci)) {
        if ($l -match '^\s*([A-Z][A-Z_]*_VERSION):\s*(\S+)\s*$') { $CiPins[$Matches[1]] = $Matches[2] }
    }
}

function Compare-ToolWithCi([string]$label, [string]$pinKey, [string]$exePath) {
    if (-not $CiPins.ContainsKey($pinKey)) {
        Write-Host "    WARN CI declares no $pinKey, so the local $label version cannot be compared" -ForegroundColor Yellow
        return
    }
    $pin = $CiPins[$pinKey]
    $got = $null
    foreach ($l in (& $go version -m $exePath 2>$null)) {
        if ($l -match '^\s+mod\s+\S+\s+(v\S+)\s') { $got = $Matches[1]; break }
    }
    if (-not $got) {
        Write-Host "    WARN could not read the $label build info; CI runs $pin" -ForegroundColor Yellow
        return
    }
    if ($got -ne $pin) {
        Write-Host "    WARN $label in PATH is $got but CI pins $pin - this is not the same check CI runs." -ForegroundColor Yellow
        Write-Host "         An older scanner reports fewer advisories, not fewer problems." -ForegroundColor Yellow
    } else {
        Write-Host "    OK  $label $got matches the CI pin" -ForegroundColor Green
    }
}
Read-CiToolPins

# ------------------------------------------------------------------ tasks --
# Explicit and idempotent: regular build/test commands never edit Git config.
function Install-Hooks {
    if (-not $gitPath) { Write-Skip 'git not found -- git hooks not installed'; return }
    $cur = (& $gitPath config --get core.hooksPath 2>$null)
    if ("$cur" -ne '.githooks') {
        & $gitPath config core.hooksPath .githooks
        if ($LASTEXITCODE -ne 0) { throw 'git config core.hooksPath failed' }
        Write-Ok 'git hooks enabled (.githooks) -- auto sign-off + fast gates are now automatic'
    }
}

function Do-Build {
    Write-Step "build $Version ($Module) for windows/amd64 -> bin\<name>.exe"
    if (-not (Test-Path $BinDir)) { New-Item -ItemType Directory -Path $BinDir | Out-Null }
    foreach ($t in $Targets) {
        $out = Join-Path $BinDir "$t.exe"
        & $go build -trimpath -ldflags ($ldflags -join ' ') -o $out "./cmd/$t"
        if ($LASTEXITCODE -ne 0) { throw "go build ./cmd/$t failed (exit $LASTEXITCODE)" }
        if (-not (Test-Path $out)) { throw "expected artifact $out was not produced" }
        Write-Ok ("{0} ({1:N0} bytes)" -f $out, (Get-Item $out).Length)
    }
    # Prove the artifact is actually executable, not just present: a 0-byte or
    # suffix-less file is the failure mode this script exists to prevent.
    & (Join-Path $BinDir "$Product.exe") version
    if ($LASTEXITCODE -ne 0) { throw "bin\$Product.exe version returned $LASTEXITCODE" }
    Write-Ok "bin\$Product.exe is runnable"
}

function Do-Test  { Write-Step 'test'; & $go test -count=1 ./...; if ($LASTEXITCODE -ne 0) { throw 'tests failed' } }

function Do-TestShort {
    Write-Step 'test -short ./... (fast tier -- long-polling integration tests skipped)'
    & $go test -short -count=1 ./...
    if ($LASTEXITCODE -ne 0) { throw 'fast-tier tests failed' }
}

function Do-Fast {
    # The pre-push hook (.githooks/pre-push) runs the same three steps directly
    # through `go`, because this script cannot be assumed to exist on every
    # machine that pushes.
    Write-Step 'fast tier (pre-push parity): go build ./... + go vet ./... + go test -short ./...'
    & $go build ./...
    if ($LASTEXITCODE -ne 0) { throw 'go build failed' }
    Do-Vet
    Do-TestShort
}

function Do-Race  { Write-Step 'test -race ./... (ALL packages)'; & $go test -race -count=1 ./...; if ($LASTEXITCODE -ne 0) { throw 'race tests failed' } }
function Do-Vet   { Write-Step 'go vet'; & $go vet ./...; if ($LASTEXITCODE -ne 0) { throw 'go vet failed' } }

function Do-Fmt {
    Write-Step 'gofmt -l'
    $gofmt = Require-Tool 'gofmt'
    $bad = @(& $gofmt -l . 2>$null |
             Where-Object { $_ -notmatch '^(tmp-audit|dist)[\\/]' })
    if ($bad.Count -gt 0) { $bad | ForEach-Object { Write-Host "  not formatted: $_" }; throw 'gofmt check failed' }
    Write-Ok 'gofmt clean'
}

function Do-Lint {
    Write-Step 'golangci-lint run ./...'
    $gl = Get-Tool 'golangci-lint'
    if (-not $gl) { Write-Skip 'golangci-lint not installed (CI job `quality` runs it)'; return }
    Compare-ToolWithCi 'golangci-lint' 'GOLANGCI_VERSION' $gl
    & $gl run ./...
    if ($LASTEXITCODE -ne 0) { throw 'golangci-lint failed' }
}

function Do-Vuln {
    Write-Step 'govulncheck ./...'
    $gv = Get-Tool 'govulncheck'
    if (-not $gv) { Write-Skip 'govulncheck not installed (CI job `quality` runs it)'; return }
    Compare-ToolWithCi 'govulncheck' 'GOVULNCHECK_VERSION' $gv
    & $gv ./...
    if ($LASTEXITCODE -ne 0) { throw 'govulncheck found vulnerabilities' }
}

function Do-Cover {
    Write-Step 'coverage (all packages, -coverpkg=./...)'
    & $go test -count=1 -covermode=atomic '-coverpkg=./...' '-coverprofile=coverage.out' ./...
    if ($LASTEXITCODE -ne 0) { throw 'coverage test run failed' }
    & $go tool cover '-func=coverage.out' | Select-Object -Last 1
}

function Do-Gate {
    Write-Step "coverage gate >= $CoverageMin%"
    if (-not (Test-Path (Join-Path $RepoRoot 'coverage.out'))) { Do-Cover }
    Push-Location (Join-Path $RepoRoot '.release/tools')
    try {
        & $go run ./covergate -file ../../coverage.out -min $CoverageMin
        if ($LASTEXITCODE -ne 0) { throw "coverage below ${CoverageMin}%" }
        & $go run ./covergate -file ../../coverage.out -pkg $ShippedPackages -pkg-min $CoveragePackageMin
        if ($LASTEXITCODE -ne 0) { throw "shipped package coverage below ${CoveragePackageMin}%" }
    } finally { Pop-Location }
}

function Do-Smoke {
    Write-Step 'boot smoke: start server, GET /api/v1/health, SIGTERM/Stop, expect clean exit'
    if (-not (Test-Path (Join-Path $BinDir "$Product.exe"))) { Do-Build }
    & (Join-Path $PSScriptRoot 'smoke.ps1') -BinPath (Join-Path $BinDir "$Product.exe")
    if ($LASTEXITCODE -ne 0) { throw "boot smoke failed (exit $LASTEXITCODE)" }
}

function Do-Docker {
    Write-Step "docker build -t $ImageTag ."
    $dk = Get-Tool 'docker'
    if (-not $dk) { Write-Skip 'docker not installed'; return }
    & $dk build -t $ImageTag .
    if ($LASTEXITCODE -ne 0) { throw 'docker build failed' }
    & $dk run --rm $ImageTag version
    if ($LASTEXITCODE -ne 0) { throw 'container version check failed' }
}

function Do-Release {
    Write-Step 'release pipeline verification (snapshot, no publish)'
    Push-Location (Join-Path $RepoRoot '.release/tools')
    try {
        & $go run ./relcheck -root ../..
        if ($LASTEXITCODE -ne 0) { throw 'relcheck failed' }
    } finally { Pop-Location }
    $gr = Get-Tool 'goreleaser'
    if (-not $gr) { Write-Skip 'goreleaser not installed; ran relcheck only'; return }
    Compare-ToolWithCi 'goreleaser' 'GORELEASER_VERSION' $gr
    & $gr check
    if ($LASTEXITCODE -ne 0) { throw 'goreleaser check failed' }
    # sbom and sign are skipped because they shell out to syft and cosign, which
    # only exist on the CI publish path. Running them here would fail every time
    # with "executable file not found in %PATH%" on any machine that is not the
    # release runner, and the message says nothing about why. This matches the
    # dry run documented in .goreleaser.yaml and release.yml.
    & $gr release --snapshot --clean --skip=publish,sbom,sign
    if ($LASTEXITCODE -ne 0) { throw 'goreleaser snapshot release failed' }
    Write-Ok "artifacts in .\dist (check dist\checksums.txt)"
}

function Do-Clean {
    Write-Step 'clean'
    foreach ($p in @($BinDir, (Join-Path $RepoRoot 'dist'),
                       (Join-Path $RepoRoot 'coverage.out'),
                       (Join-Path $RepoRoot 'coverage.html'))) {
        if (Test-Path $p) { Remove-Item -Recurse -Force $p; Write-Ok "removed $p" }
    }
}

function Do-Fix {
    Write-Step 'auto-fix: gofmt -w + golangci-lint run --fix + oxlint --fix'
    $gofmt = Require-Tool 'gofmt'
    & $gofmt -l -w .
    if ($LASTEXITCODE -ne 0) { throw 'gofmt -w failed' }
    $gl = Get-Tool 'golangci-lint'
    if ($gl) {
        Compare-ToolWithCi 'golangci-lint' 'GOLANGCI_VERSION' $gl
        & $gl run --fix ./...
        if ($LASTEXITCODE -ne 0) { throw 'golangci-lint --fix failed' }
    } else { Write-Skip 'golangci-lint not installed (CI job `quality` runs it)' }
    if (Test-Path (Join-Path $RepoRoot 'web\canvas\node_modules')) {
        Push-Location (Join-Path $RepoRoot 'web\canvas')
        try {
            & npx oxlint --fix
            if ($LASTEXITCODE -ne 0) { throw 'oxlint --fix failed' }
        } finally { Pop-Location }
    } else { Write-Skip 'canvas node_modules missing -- skipping oxlint --fix' }
    Write-Ok 'fix done -- verify with: pwsh .release/build.ps1 -Task fmt'
}

function Do-CanvasSync {
    # Same contract as the Makefile's canvas-sync: copy FIRST, delete SECOND --
    # emptying pkg/api/dist first breaks a concurrent `//go:embed all:dist`
    # compile -- then prune stale hashed assets and verify the trees match.
    Write-Step 'canvas-sync: npm ci + test + build, sync into pkg/api/dist, verify'
    $npm = Require-Tool 'npm'
    $canvas = Join-Path $RepoRoot 'web\canvas'
    Push-Location $canvas
    try {
        & $npm ci;            if ($LASTEXITCODE -ne 0) { throw 'npm ci failed' }
        & $npm test;          if ($LASTEXITCODE -ne 0) { throw 'canvas tests failed' }
        & $npm run build;     if ($LASTEXITCODE -ne 0) { throw 'canvas build failed' }
    } finally { Pop-Location }

    $src = Join-Path $canvas 'dist'
    $dst = Join-Path $RepoRoot 'pkg\api\dist'
    if (-not (Test-Path $src)) { throw "expected build output $src was not produced" }
    if (-not (Test-Path $dst)) { New-Item -ItemType Directory -Path $dst | Out-Null }

    Copy-Item -Path (Join-Path $src '*') -Destination $dst -Recurse -Force

    $fresh = Get-ChildItem $src -Recurse -File | ForEach-Object { $_.FullName.Substring($src.Length + 1) }
    Get-ChildItem $dst -Recurse -File | ForEach-Object {
        $rel = $_.FullName.Substring($dst.Length + 1)
        if ($fresh -notcontains $rel) {
            Remove-Item -Force $_.FullName
            Write-Host "    pruned stale: $rel"
        }
    }

    $hash = {
        param($root)
        Get-ChildItem $root -Recurse -File | Sort-Object FullName | ForEach-Object {
            "{0}={1}" -f $_.FullName.Substring($root.Length + 1), (Get-FileHash $_.FullName -Algorithm SHA256).Hash
        }
    }
    $cmp = Compare-Object (& $hash $src) (& $hash $dst)
    if ($cmp) {
        $cmp | ForEach-Object { Write-Host "    differs: $($_.InputObject)" }
        throw 'pkg/api/dist does not match web/canvas/dist after sync'
    }
    & $go build ./...
    if ($LASTEXITCODE -ne 0) { throw 'go build after embed sync failed' }
    Write-Ok 'pkg/api/dist matches web/canvas/dist and still compiles'
}

function Do-Version {
    Write-Step 'build metadata'
    [pscustomobject]@{
        Version=$Version; GitCommit=$GitCommit; BuildDate=$BuildDate;
        Module=$Module; Go=(& $go version); BinSuffix='.exe'; Targets=($Targets -join ',')
    } | Format-List
}

switch ($Task) {
    'build'       { Do-Build }
    'test'        { Do-Test }
    'test-short'  { Do-TestShort }
    'fast'        { Do-Fast }
    'race'        { Do-Race }
    'fmt'         { Do-Fmt }
    'vet'         { Do-Vet }
    'lint'        { Do-Lint }
    'vuln'        { Do-Vuln }
    'cover'       { Do-Cover }
    'gate'        { Do-Gate }
    'smoke'       { Do-Smoke }
    'docker'      { Do-Docker }
    'release'     { Do-Release }
    'clean'       { Do-Clean }
    'hooks'       { Install-Hooks }
    'fix'         { Do-Fix }
    'canvas-sync' { Do-CanvasSync }
    'version'     { Do-Version }
    'all'         { Do-Fmt; Do-Vet; Do-Lint; Do-Build; Do-Test; Do-Race; Do-Gate; Do-Smoke }
    default       { Do-Build }
}

Write-Host "`nTask '$Task' completed." -ForegroundColor Green
exit 0
