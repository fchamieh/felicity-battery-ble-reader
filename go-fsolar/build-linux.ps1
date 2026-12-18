# build-linux.ps1 — build Felicity Battery Watch for Linux from Windows, via a
# Podman build container (slim wails-cross image, see
# cmd/felicity-battery-watch/build/docker/Dockerfile.linux).
#
# Usage:
#   pwsh ./build-linux.ps1            # build the linux/amd64 GUI binary
#   pwsh ./build-linux.ps1 -Smoke     # ...and run the headless (Xvfb) smoke test
#   pwsh ./build-linux.ps1 -RebuildImage
#
# Prerequisites:
#   - podman with a running machine (started automatically if needed)
#   - Go, Task, wails3 and Node/npm on the host (see the app README)
#
# The whole go-fsolar tree is mounted read-write at /work so the app module's
# `replace fsolar => ../..` resolves inside the container. Do NOT use
# `wails3 tool docker-mounts` here: on Windows it mounts the repo at /, which
# shadows the container rootfs and breaks the image.
#
# Artifact: cmd/felicity-battery-watch/bin/felicity-battery-watch-linux-<arch>

param(
    [string]$Arch = "amd64",
    [switch]$Smoke,
    [switch]$RebuildImage
)

$ErrorActionPreference = "Stop"
$root   = $PSScriptRoot                                  # go-fsolar/
$appDir = Join-Path $root "cmd/felicity-battery-watch"
$image  = "wails-cross-linux"
$art    = Join-Path $appDir "bin/felicity-battery-watch-linux-$Arch"

function Step([string]$msg) { Write-Host "`n==> $msg" -ForegroundColor Cyan }

# --- 0. podman + machine ------------------------------------------------------
Step "Checking podman"
$podmanVer = & podman --version
Write-Host "    $podmanVer"
$ml = & podman machine list --format json | ConvertFrom-Json
if (-not ($ml | Where-Object { $_.Running })) {
    $default = ($ml | Select-Object -First 1).Name   # plain name; no '*' marker
    Step "Starting podman machine '$default'"
    & podman machine start $default
    if ($LASTEXITCODE -ne 0) { throw "podman machine start failed (exit $LASTEXITCODE)" }
}

# --- 1. frontend on the host (bindings + vite build -> frontend/dist) --------
Step "Building frontend on host (task common:build:frontend)"
Push-Location $appDir
try {
    & task common:build:frontend
    if (-not (Test-Path (Join-Path $appDir "frontend/dist/index.html"))) {
        throw "frontend/dist/index.html missing after task common:build:frontend"
    }
}
finally {
    Pop-Location
}

# --- 2. build image -----------------------------------------------------------
# `podman image exists` signals via exit code only (no stdout), so it must be
# tested explicitly — embedded in an if-condition it always evaluates falsy.
& podman image exists $image
if (-not $RebuildImage -and $LASTEXITCODE -eq 0) {
    Step "Build image $image already present (use -RebuildImage to force)"
}
else {
    Step "Building image $image (first run: several minutes)"
    & podman build -t $image -f (Join-Path $appDir "build/docker/Dockerfile.linux") (Join-Path $appDir "build/docker")
    if ($LASTEXITCODE -ne 0) { throw "podman build failed (exit $LASTEXITCODE)" }
}

# --- 3. mount the tree space-free --------------------------------------------
# The Windows podman CLI corrupts -v arguments that contain spaces (its
# Windows->WSL path conversion drops the source, so podman sees ":-/work"),
# and this checkout path contains spaces. Mount through a junction in the user
# profile (no spaces) instead; WSL resolves the junction via the Windows API.
Step "Ensuring space-free mount point"
$junction = Join-Path $env:USERPROFILE "fsw-go"
if (Test-Path $junction) {
    $item = Get-Item $junction
    if ($item.LinkType -ne "Junction" -or $item.Target -ne $root) {
        throw "$junction exists but is not a junction to $root — fix it manually."
    }
}
else {
    New-Item -ItemType Junction -Path $junction -Target $root | Out-Null
    Write-Host "    created junction $junction -> $root"
}
if (-not (Test-Path (Join-Path $junction "go.mod"))) { throw "junction $junction does not resolve to the go-fsolar tree" }
$driveLetter = $junction.Substring(0,1).ToLower()
$wslRoot = "/mnt/$driveLetter" + ($junction.Substring(2) -replace "\\","/")

# --- 4. preflight: the tree must be visible inside the VM ----------------------
Step "Preflight: mount check"
& podman run --rm -v "${wslRoot}:/work" alpine sh -c "test -f /work/go.mod -a -f /work/cmd/felicity-battery-watch/frontend/dist/index.html && echo MOUNT-OK"
if ($LASTEXITCODE -ne 0) {
    throw "go-fsolar tree not visible from the podman VM ($wslRoot)."
}

# --- 5. build -----------------------------------------------------------------
Step "Building linux/$Arch binary in container"
& podman run --rm `
    -w "/work/cmd/felicity-battery-watch" `
    -v "${wslRoot}:/work" `
    -v "fsw-gomodcache:/go" `
    -e APP_NAME="felicity-battery-watch" `
    $image "linux" $Arch
if ($LASTEXITCODE -ne 0) { throw "container build failed (exit $LASTEXITCODE)" }

# --- 5. artifact ----------------------------------------------------------------
if (-not (Test-Path $art)) {
    throw "artifact not found: $art"
}
$fi = Get-Item $art
Write-Host "`n==> Built: $($fi.FullName) ($([math]::Round($fi.Length / 1MB, 1)) MB)" -ForegroundColor Green

# --- 6. optional headless smoke test -------------------------------------------
# Notes on the invocation (all verified):
#   --privileged  the WebKitGTK 6.0 web process is bwrap-sandboxed; without
#                 user namespaces (plain container) it dies with
#                 "bwrap: Creating new namespace failed" -> SIGTRAP.
#   --entrypoint  the image's ENTRYPOINT is build.sh.
#   manual Xvfb   xvfb-run needs xauth, which the image doesn't ship.
#   exit $ec      the container exits with the app's code so $LASTEXITCODE
#                 is 124 (killed by timeout = app stayed up = pass).
if ($Smoke) {
    Step "Smoke test: 15 s under Xvfb (expect exit 124 = timeout, i.e. app stayed up)"
    & podman run --rm --privileged `
        --entrypoint /bin/sh `
        -w "/work/cmd/felicity-battery-watch" `
        -v "${wslRoot}:/work" `
        -e GDK_BACKEND="x11" -e WEBKIT_DISABLE_COMPOSITING_MODE="1" -e LIBGL_ALWAYS_SOFTWARE="1" `
        $image -c "Xvfb :99 -screen 0 1280x800x24 >/dev/null 2>&1 & sleep 2; DISPLAY=:99 timeout 15 ./bin/felicity-battery-watch-linux-$Arch >/tmp/app.log 2>&1; ec=`$?; echo SMOKE-EXIT=`$ec; sed -n 1,20p /tmp/app.log; exit `$ec"
    if ($LASTEXITCODE -eq 124) {
        Write-Host "==> Smoke test passed (app alive until timeout)" -ForegroundColor Green
        exit 0
    }
    Write-Host "==> Smoke test FAILED: exit $LASTEXITCODE (124 = pass). Inspect the log above." -ForegroundColor Red
    exit 1
}
exit 0
