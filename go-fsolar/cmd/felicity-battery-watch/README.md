# Felicity Battery Watch

Cross-platform desktop monitor for Felicity Solar batteries. Watch pack SOC (%) and
remaining energy (kWh) every 60 s over the battery's **WiFi hotspot (TCP, default)**
or over **Bluetooth LE**.

WiFi mode and Bluetooth mode are both flaky-link safe: each scheduled reading
opens a fresh connection, requests realtime data, and closes the connection
before the next poll. This avoids half-closed sockets on the battery's
single-client monitor port and keeps the BLE GATT link down between readings.

Built with [Wails v3](https://wails.io) (vanilla JS + Vite frontend) on top of the
shared `fsolar/pkg/fsolar` library — the same code the `fsolar` CLI uses.

## Prerequisites

| Tool | Version | Notes |
|---|---|---|
| Go | 1.27+ | `go version` |
| Node + npm | 20+ | the frontend is Vite 8 |
| [Task](https://taskfile.dev) | 3.x | Wails v3 drives builds through `Taskfile.yml` |
| `wails3` CLI | v3.1.0 | `go install github.com/wailsapp/wails/v3/cmd/wails3@v3.1.0` |
| WebView2 runtime | any recent | preinstalled on Windows 11; `wails3 doctor` reports it |

No C compiler is needed on Windows: the build runs `CGO_ENABLED=0` and Bluetooth
comes from [`tinygo.org/x/bluetooth`](https://tinygo.org) (WinRT / CoreBluetooth /
BlueZ in pure Go). macOS needs Xcode (CGO); Linux needs CGO + GTK4 + WebKitGTK 6.0
dev headers — or just run the Podman build below, which brings its own toolchain.

`wails3 doctor` prints a toolchain report if something is missing.

## Build

```sh
cd go-fsolar/cmd/felicity-battery-watch

wails3 build          # production → bin/felicity-battery-watch(.exe)
wails3 dev            # hot reload: Vite on :9245 + rebuild on .go changes
wails3 package        # installer: NSIS on Windows, .app/.dmg on macOS
```

`wails3 build` does everything in order: `go mod tidy` → `wails3 generate bindings`
→ `npm install` → `vite build` (→ `frontend/dist`, embedded with `go:embed`) →
`wails3 generate syso` (Windows icon/version info) → `go build -tags production
-ldflags "-w -s -H windowsgui"`.

Run it with `wails3 task run`, or just launch the binary:

```sh
bin/felicity-battery-watch.exe                 # Windows
./bin/felicity-battery-watch                   # Linux / macOS
```

### Build for Linux (from Windows, via Podman)

The stock Wails flow (`wails3 task setup:docker` + `wails3 build GOOS=linux`)
doesn't work on this machine: there is no `docker` CLI, the stock `wails-cross`
image ships Go 1.26 while official golang images pin `GOTOOLCHAIN=local` (this
module needs 1.27), and `wails3 tool docker-mounts` mounts the repo at `/`,
which shadows the container rootfs. Instead, use the slim Podman image:

```sh
pwsh .\build-linux.ps1            # from go-fsolar/  (or: pwsh go-fsolar/build-linux.ps1)
pwsh .\build-linux.ps1 -Smoke     # + 15 s headless (Xvfb) boot test
pwsh .\build-linux.ps1 -RebuildImage
```

It builds the frontend on the host, then builds the `wails-cross-linux` image
once (`build/docker/Dockerfile.linux`: golang:1.27-trixie + gcc + GTK4 /
WebKitGTK-6.0 dev + Xvfb), mounts the whole `go-fsolar/` tree at `/work` (the
app module's `replace fsolar => ../..` needs the parent tree), and runs
`go build -tags production` inside. Artifact:
`cmd/felicity-battery-watch/bin/felicity-battery-watch-linux-amd64` (~11 MB, ELF).

Gotchas the script already works around:

- The Windows `podman` CLI mangles `-v` paths that contain spaces, so the tree
  is mounted through a space-free junction `~\fsw-go` (created automatically).
  Never use `wails3 tool docker-mounts` for this — it mounts the repo at `/`.
- The `-Smoke` run needs `--privileged`: the WebKitGTK 6.0 web process is
  bwrap-sandboxed and needs user namespaces, which a plain container denies
  (`bwrap: Creating new namespace failed` → SIGTRAP). On a real desktop this
  is not an issue.
- `amd64` only: the shared `build.sh` has no arm64 C cross-compiler path on an
  x86_64 host (an emulated arm64 container would be the follow-up).

Running it on a Linux machine:

```sh
# Debian/Ubuntu — GTK4 + WebKitGTK 6.0 (bluez only needed for BLE; TCP mode works without it)
sudo apt install libgtk-4-1t64 libwebkitgtk-6.0-0 bluez
# Fedora
sudo dnf install gtk4 webkitgtk6.0 bluez

./felicity-battery-watch-linux-amd64                       # Bluetooth
./felicity-battery-watch-linux-amd64 -via tcp -host 192.168.155.1 -port 53970
```

### Other targets

```sh
wails3 build ARCH=arm64                    # Windows ARM64
wails3 build GOOS=darwin                   # run this on a Mac (Xcode)
wails3 package FORMAT=msix                 # Windows MSIX (wails3 task install:msix:tools)
```

## Usage — WiFi hotspot (TCP, default)

Pick **WiFi · TCP** (selected by default), set host and port, press **Connect**
(Enter in either field works too). The app starts watching and polls every 60 s.

To tolerate flaky hotspot links, **each poll does a fresh `connect → request → disconnect`**
cycle. If a read fails, the watch loop keeps running and retries on the next poll.

| Situation | Host | Port |
|---|---|---|
| PC joined to the battery's own AP | `192.168.155.1` | `53970` |
| PC reaching it through the phone/adb relay | `127.0.0.1` | `53970` |

The app does not auto-connect on startup; press **Connect** once the PC/network path
is ready.

## Usage — Bluetooth LE

1. Windows Settings → **Bluetooth on**; power the battery within range.
2. Switch to **Bluetooth** and press **Scan 10s**. Scanning is on-demand only — it
   never starts automatically. Felicity batteries advertise as `F` + DevSN (e.g.
   `F072604825024250800`) and are listed strongest RSSI first. Other Bluetooth
   devices are hidden by default; tick **Show all Bluetooth devices** to reveal
   them from the same scan.
3. Tap a Felicity battery → the app performs a connect → read → disconnect cycle
   and shows SOC %, remaining kWh, voltage, current and capacity. If the first
   read fails, the app stays on the scan list with the error so you can tap the
   device again.
4. Readings repeat every 60 s, each over a fresh BLE link (nothing stays
   connected between polls). **Read now** does an immediate connect/read/disconnect;
   **Disconnect / Back** returns to scanning. Double-click the gauge card for the
   frameless SOC-only view, which also shows the last successful read time or a
   warning sign with the error when a read fails.

The BLE service is `6e6f736a-4643-4d44-8fa9-0fafd005e455`, write characteristic `ISRX`
(handle `0x11`), notifications from `ISTX` (handle `0x0E`) — see
[PROTOCOL.md](../../PROTOCOL.md).

The battery's hotspot is a DHCP server at `192.168.155.1` and its monitor socket
listens on `53970`. If Windows refuses that AP (it does: the battery's WPA2 group
ciphers include WEP40/WEP104, which Windows 11 rejects), bridge it through the
phone — see [go-fsolar/README.md](../README.md#wifi-tcp-mode):

```sh
GOOS=android GOARCH=arm64 CGO_ENABLED=0 go build -o relay ../tools/relay
adb push relay /data/local/tmp/relay
adb shell 'chmod 755 /data/local/tmp/relay; /data/local/tmp/relay -listen 127.0.0.1:53970 -target 192.168.155.1:53970 &'
adb forward tcp:53970 tcp:53970
```

then set host `127.0.0.1`, port `53970` in the app.

### Launch flags

WiFi/TCP is the default. The transport can be fixed at launch:

```sh
bin/felicity-battery-watch.exe                       # WiFi/TCP (default)
bin/felicity-battery-watch.exe -via tcp -host 127.0.0.1 -port 53970
bin/felicity-battery-watch.exe -via tcp              # 192.168.155.1:53970
bin/felicity-battery-watch.exe -via ble              # Bluetooth
```

The battery serves **one TCP client at a time** and does not recover well from a
half-closed socket. Both WiFi watch mode and Bluetooth watch mode use a fresh
connection per reading (`connect → request → disconnect`) and retry on the
normal 60 s schedule when a later read fails. The app does not scan, connect,
or watch automatically on startup; press **Scan** / **Connect** explicitly.
Press **Disconnect** / **Back** or switch transport to stop watching.

## Formula

`Remaining kWh = SOC% ÷ 100 × Voltage(V) × Capacity(Ah) ÷ 1000`

Pack (EMS) values are preferred when the device reports them; the per-battery
(BMS) values are the fallback. `65535` / `32767` / `null` mean "not measured".

## Notes

- macOS builds ask for Bluetooth permission — `NSBluetoothAlwaysUsageDescription`
  is already in `build/darwin/Info.plist` / `Info.dev.plist`.
- `frontend/dist`, `frontend/bindings` and `frontend/node_modules` are generated
  and gitignored. A plain `go build` in this directory therefore fails with
  `pattern all:frontend/dist: no matching files found` until `wails3 build` (or
  `wails3 task common:build:frontend`) has run once.
- `frontend/bindings/` is regenerated with `-clean=true` on every build: change
  `battery_service.go`, never the generated JS.
- Tests: `go test ./...` covers payload decoding, address parsing and the
  transport switch.

## Wails service surface

| Method | Purpose |
|---|---|
| `Scan(seconds)` | on-demand BLE scan (refused while watching or in TCP mode) → `[]BatteryDevice` |
| `Connect(deviceID)` | start BLE watch (fresh connect/read/disconnect per poll); fails without starting a watch if the first read fails |
| `ConnectTCP(host, port)` | start WiFi watch (fresh connect/read/disconnect per poll) |
| `SetTransport(mode, host, port)` | `ble` \| `tcp`; stops any live link/watch first |
| `GetTransport()` | active mode, endpoint, connected/watching flag |
| `GetReading()` | one realtime snapshot (either transport does a one-shot connect/read/disconnect) |
| `Disconnect()` | stop BLE link/watch or TCP watch |

Push events: `battery:devices`, `battery:reading`, `battery:connection`,
`battery:transport`.
