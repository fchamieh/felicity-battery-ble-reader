#!/bin/sh
# build-linux.sh — build Felicity Battery Watch for Linux on macOS, via the
# wails-cross-linux container (see cmd/felicity-battery-watch/build/docker/
# Dockerfile.linux). macOS counterpart of build-linux.ps1: same image, same
# container interface.
#
# Usage:
#   sh build-linux.sh                  # build the linux/amd64 GUI binary
#   sh build-linux.sh --arch arm64     # ...linux/arm64
#   sh build-linux.sh --smoke          # ...and run the headless (Xvfb) smoke test
#   sh build-linux.sh --rebuild-image  # ...force-rebuilding the cross image
#   sh build-linux.sh --out DIR        # ...and copy the artifact to DIR
#   sh build-linux.sh --runtime podman # ...forcing a runtime (default: auto)
#
# Prerequisites:
#   - Docker Desktop or podman (a stopped podman machine is started automatically)
#   - Go, Task, wails3 and Node/npm on the host (see the app README)
#
# The whole go-fsolar tree is mounted at /work so the app module's
# `replace fsolar => ../..` resolves inside the container. No junction
# workaround is needed (that is a Windows/WSL podman bug): macOS docker/podman
# mount paths with spaces fine. Caveat: a podman machine only shares $HOME and
# /tmp, so keep the repo under $HOME when using podman.
#
# Artifact: cmd/felicity-battery-watch/bin/felicity-battery-watch-linux-<arch>

set -eu

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
Step() { printf '\n==> %s\n' "$1"; }

usage() {
    cat <<EOF
build-linux.sh — build Felicity Battery Watch for Linux on macOS (container cross-compile)

Usage: sh build-linux.sh [options]

Options:
  --arch <amd64|arm64>        target architecture (default: amd64)
  --runtime <docker|podman>   force a container runtime (default: auto-detect)
  --rebuild-image             rebuild the wails-cross-linux image even if present
  --smoke                     run a headless (Xvfb) smoke test after building
  --out DIR                   copy the built binary into DIR
  -h, --help                  show this help

Prerequisites: Docker Desktop or podman; Go, Task, wails3, Node/npm on the host.

Apple Silicon notes:
  - linux/amd64 runs under emulation: Docker Desktop supports it (slower,
    especially the first image build); podman machines are arm64-only and
    cannot run amd64 containers — use --arch arm64 or Docker Desktop there.
  - linux/arm64 builds natively and is fast.
EOF
}

# --- arguments ----------------------------------------------------------------
ARCH=amd64
RUNTIME=""
REBUILD_IMAGE=false
SMOKE=false
OUT_DIR=""

while [ $# -gt 0 ]; do
    case "$1" in
        --arch)          ARCH="${2:-}";    [ -n "$ARCH" ]    || die "--arch needs a value";    shift 2 ;;
        --runtime)       RUNTIME="${2:-}"; [ -n "$RUNTIME" ] || die "--runtime needs a value"; shift 2 ;;
        --rebuild-image) REBUILD_IMAGE=true;                             shift    ;;
        --smoke)         SMOKE=true;                                     shift    ;;
        --out)           OUT_DIR="${2:-}"; [ -n "$OUT_DIR" ] || die "--out needs a value";    shift 2 ;;
        -h|--help)       usage; exit 0 ;;
        *)               printf 'error: unexpected argument: %s\n\n' "$1" >&2; usage >&2; exit 1 ;;
    esac
done

case "$ARCH" in
    amd64|x86_64)  ARCH=amd64 ;;
    arm64|aarch64) ARCH=arm64 ;;
    *)             die "unsupported arch: $ARCH (want amd64 or arm64)" ;;
esac
case "$RUNTIME" in
    ""|docker|podman) ;;
    *)               die "--runtime must be docker or podman" ;;
esac

ROOT_DIR=$(cd "$(dirname "$0")" && pwd)                # go-fsolar/
APP_DIR="$ROOT_DIR/cmd/felicity-battery-watch"
IMAGE="wails-cross-linux"
ART="$APP_DIR/bin/felicity-battery-watch-linux-$ARCH"
HOST_GOARCH=$(uname -m | sed -e 's/^x86_64$/amd64/' -e 's/^arm64$/arm64/')

# --- 0. host prerequisites ----------------------------------------------------
for t in go task wails3 npm; do
    command -v "$t" >/dev/null 2>&1 || die "$t not found — needed for the host-side frontend build (see the app README)"
done

# --- 1. container runtime -----------------------------------------------------
Step "Detecting container runtime"
if [ -z "$RUNTIME" ]; then
    if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
        RUNTIME=docker
    elif command -v podman >/dev/null 2>&1; then
        RUNTIME=podman
    else
        die "neither Docker nor podman found — install one of them first"
    fi
fi
command -v "$RUNTIME" >/dev/null 2>&1 || die "$RUNTIME not found"
echo "    using $RUNTIME"

if [ "$RUNTIME" = podman ] && ! podman info >/dev/null 2>&1; then
    Step "Starting podman machine"
    podman machine start || die "podman machine could not be started — run: podman machine init && podman machine start"
fi

# --- 2. target vs host arch (emulation flag) ----------------------------------
PLATFORM=""
if [ "$HOST_GOARCH" != "$ARCH" ]; then
    PLATFORM="--platform linux/$ARCH"
    if [ "$RUNTIME" = podman ]; then
        echo "warning: the podman machine runs $HOST_GOARCH only and cannot emulate $ARCH containers —"
        echo "         this build will likely fail. Use --arch $HOST_GOARCH, or Docker Desktop."
    else
        echo "note: target linux/$ARCH on a $HOST_GOARCH host — runs under emulation (slower)"
    fi
fi

# --- 3. frontend on the host (bindings + vite build -> frontend/dist) ---------
Step "Building frontend on host (task common:build:frontend)"
(cd "$APP_DIR" && task common:build:frontend)
[ -f "$APP_DIR/frontend/dist/index.html" ] || die "frontend/dist/index.html missing after task common:build:frontend"

# --- 4. build image -----------------------------------------------------------
# Reuse the image only when its arch matches the target; a mismatched image
# would need rebuilding anyway (with --platform when cross-emulating).
Step "Checking build image $IMAGE"
IMG_ARCH=$("$RUNTIME" image inspect "$IMAGE" --format '{{.Architecture}}' 2>/dev/null || echo "")
if [ "$REBUILD_IMAGE" != true ] && [ "$IMG_ARCH" = "$ARCH" ]; then
    echo "    present ($IMG_ARCH) — use --rebuild-image to force"
else
    Step "Building image $IMAGE (several minutes on first run, much longer under emulation)"
    # shellcheck disable=SC2086  # PLATFORM is intentionally word-split when set
    "$RUNTIME" build $PLATFORM -t "$IMAGE" \
        -f "$APP_DIR/build/docker/Dockerfile.linux" \
        "$APP_DIR/build/docker"
fi

# --- 5. preflight: the tree must be visible inside the VM ----------------------
Step "Preflight: mount check"
"$RUNTIME" run --rm -v "$ROOT_DIR:/work" alpine \
    sh -c 'test -f /work/go.mod && test -f /work/cmd/felicity-battery-watch/frontend/dist/index.html' \
    >/dev/null 2>&1 \
    || die "go-fsolar tree not visible from the container ($ROOT_DIR). With podman on macOS only \$HOME and /tmp are shared — move the repo under \$HOME, add the share, or use Docker Desktop."

# --- 6. build ------------------------------------------------------------------
Step "Building linux/$ARCH binary in container"
# shellcheck disable=SC2086
"$RUNTIME" run --rm $PLATFORM \
    -w "/work/cmd/felicity-battery-watch" \
    -v "$ROOT_DIR:/work" \
    -v "fsw-gomodcache:/go" \
    -e APP_NAME="felicity-battery-watch" \
    "$IMAGE" linux "$ARCH" \
    || die "container build failed"

# --- 7. artifact ---------------------------------------------------------------
[ -f "$ART" ] || die "artifact not found: $ART"
SIZE=$(ls -lh "$ART" | awk '{print $5}')
printf '\n==> Built: %s (%s)\n' "$ART" "$SIZE"

if [ -n "$OUT_DIR" ]; then
    mkdir -p "$OUT_DIR"
    cp -f "$ART" "$OUT_DIR/"
    SHA=$(shasum -a 256 "$ART" | awk '{print $1}')
    SHA_COPY=$(shasum -a 256 "$OUT_DIR/$(basename "$ART")" | awk '{print $1}')
    [ "$SHA" = "$SHA_COPY" ] || die "copy verification failed for $OUT_DIR"
    printf '==> Copied: %s (sha256 %s)\n' "$OUT_DIR/$(basename "$ART")" "$SHA"
fi

# --- 8. optional headless smoke test -------------------------------------------
# Mirrors build-linux.ps1 -Smoke. Notes (all verified on the Windows side):
#   --privileged  the WebKitGTK web process is bwrap-sandboxed; without user
#                 namespaces it dies with "bwrap: Creating new namespace failed".
#   --entrypoint  the image's ENTRYPOINT is build.sh.
#   manual Xvfb   xvfb-run needs xauth, which the image doesn't ship.
#   exit 124      killed by timeout = app stayed up = pass.
if [ "$SMOKE" = true ]; then
    Step "Smoke test: 15 s under Xvfb (expect exit 124 = timeout, i.e. app stayed up)"
    if [ -n "$PLATFORM" ]; then
        echo "note: emulated target — app startup may exceed the 15 s window; a slow FAIL is inconclusive"
    fi
    set +e
    # shellcheck disable=SC2086
    "$RUNTIME" run --rm --privileged --entrypoint /bin/sh $PLATFORM \
        -w "/work/cmd/felicity-battery-watch" \
        -v "$ROOT_DIR:/work" \
        -e GDK_BACKEND=x11 -e WEBKIT_DISABLE_COMPOSITING_MODE=1 -e LIBGL_ALWAYS_SOFTWARE=1 \
        "$IMAGE" -c 'Xvfb :99 -screen 0 1280x800x24 >/dev/null 2>&1 & sleep 2; DISPLAY=:99 timeout 15 ./bin/felicity-battery-watch-linux-'"$ARCH"' >/tmp/app.log 2>&1; ec=$?; echo SMOKE-EXIT=$ec; sed -n 1,20p /tmp/app.log; exit $ec'
    ec=$?
    set -e
    if [ "$ec" -eq 124 ]; then
        echo "==> Smoke test passed (app alive until timeout)"
    else
        die "Smoke test FAILED: exit $ec (124 = pass). Inspect the log above."
    fi
fi

exit 0
