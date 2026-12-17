# Spotify Soloist directly on OpenFrame ALSA

This optional `openframe-spotify-soloist` package runs **one** Spotify Connect
target directly through the OpenFrame's configured ALSA output. The complete
audio path is:

```text
Spotify -> official ARM32 Soloist -> qemu-arm
        -> pinned ARMhf Pulse shim -> AF_UNIX PCM packets
        -> native i386 host bridge -> aplay -D default
        -> /etc/asound.conf -> OpenFrame output
```

There is no PulseAudio or PipeWire daemon, LMS plugin, ffmpeg process, guest
ALSA ioctl path, HTTP/audio relay or re-streamed network audio. One small
native host helper owns the ALSA device.

## Why a shim is needed

The official Soloist binary has PipeWire/Pulse client output and no verified
ALSA backend. [foonerd/alsa_soloist_connect](https://github.com/foonerd/alsa_soloist_connect)
provides an MIT-licensed replacement `libpulse.so.0` implementing exactly the
48 Pulse ABI symbols Soloist loads. Release `shim-v0.2.13` was built from
source revision `f0924e7a8702c34e12a625908bf1dbfbc3687461` and is validated
upstream for the Soloist builds through 1.3.10.

This is intentionally an ABI-specific third-party shim, not a general
PulseAudio replacement. If a future Soloist looks up a symbol not in that
list, startup fails and the shim must be revalidated/pinned again. The package
retains that pinned source revision and builds its Pulse ABI implementation
with OpenFrame's host-PCM transport. It installs the rebuilt ARMhf library plus
the upstream MIT licence.

## Where this belongs

OpenFrame Shop apps are normally `ofapp-*` recipes in
[openframe-apps](https://github.com/birdslikewires/openframe-apps). This add-on
crosses that boundary: it needs a systemd service, QEMU, a private foreign
architecture runtime and a root-protected credential. The Shop's app checks
correctly reject those system-level operations. This directory therefore
provides a separate `openframe-linux` package while keeping the base image and
`openframe-scripts` unchanged.

## Install

1. Configure the desired output in Settings, Audio.
2. Install the packages:

   ```sh
   sudo apt update
   sudo apt install openframe-spotify-soloist
   ```

   `openframe-spotify-soloist-armhf-runtime` and
   `openframe-spotify-soloist-qemu-arm` are exact-version dependencies. At
   build time the runtime resolves glibc, GCC/atomic and ARMhf support packages
   and their transitive dependencies with Debian Trixie apt, records
   their versions/checksums/copyrights, then installs that ARMhf library tree
   in an isolated sysroot. The QEMU package extracts only the statically linked
   i386 `qemu-arm` binary from the pinned Debian `qemu-user` package and retains
   its binary-package version, source identifier, checksum and copyright data.
   The 199.5 MiB `qemu-user` package is not installed.
3. Enter the private API key:

   ```sh
   sudo of-spotify-soloist set-api-key
   ```

   Input is not echoed. The key is stored in the root-owned mode-0600 conffile
   `/etc/openframe-spotify-soloist/api-key`. systemd copies it into a transient,
   service-readable credential and exposes only its file path to the host
   wrapper. An ARMhf preload interposer reads that credential inside QEMU and
   injects Soloist's required `--api-key` into the guest `argc`/`argv` before
   Soloist main. The key never appears in host QEMU arguments, the environment,
   service status, logs or systemd's unit properties. The pinned Pulse shim
   overwrites the guest-side argument after loading and on its first Pulse API
   call.
4. The unit is enabled at package install and skips startup until the key is
   non-empty. As soon as it starts, it downloads the official ARM32 archive
   from Spotify's CDN if the binary is absent:

   ```text
   https://soloist-builds.spotifycdn.com/soloist_release_arm32.tar.gz
   ```

   The proprietary executable is never packaged, cached in the repository or
   redistributed here; the device acquires it directly from Spotify and it
   remains under Spotify's licence. The downloader uses HTTP/1.1 with retries,
   lists the archive, extracts only the unique top-level `soloist`, verifies a
   little-endian ARMhf EABI5 ELF and runs `--version` through the real QEMU
   loader/shim path before any replacement.

   A validated build is installed atomically at
   `/var/lib/openframe-spotify-soloist/bin/soloist`. Staging is under
   `/var/lib/openframe-spotify-soloist/staging`; the previous binary is kept as
   `/var/lib/openframe-spotify-soloist/bin/soloist.bak`. A corrupt, expired or
   wrong-architecture download leaves the current binary untouched.

The Connect target name is the OpenFrame music name in
`/etc/openframe/player-name`, falling back to `OpenFrame`.

## ALSA device and volume

The wrapper always exports:

```sh
APULSE_PLAYBACK_DEVICE=default
```

That is deliberate: `default` is OpenFrame's `of-audio`-managed chain (usually a
`plug` over `dmix`, with conversion and sharing at that point). The add-on does
not open a numeric hardware card, bypass the selected output, or create a
parallel ALSA device.

`APULSE_EXTERNAL_VOLUME` is left unset by default. Soloist's Spotify volume is
then applied by the shim as sample scaling, while OpenFrame's existing hardware
or software ALSA mixer remains unchanged. Enabling external volume would make
the Spotify slider do nothing unless another controller wired the shim's
WebSocket volume events to that mixer, so it is not used here.

## QEMU and isolation

The wrapper explicitly invokes:

```text
/usr/lib/openframe-spotify-soloist/qemu/qemu-arm
  -L /usr/lib/openframe-spotify-soloist/armhf
  .../lib/ld-linux-armhf.so.3
  -E LD_PRELOAD=.../shim/libsoloist-credential.so.0:.../shim/libpulse.so.0
  -E LD_LIBRARY_PATH=.../usr/lib/arm-linux-gnueabihf
  -E OF_SOLOIST_CREDENTIAL=/run/credentials/.../soloist-api-key
  -E OF_SOLOIST_AUDIO_SOCKET=/run/openframe-spotify-soloist/audio.sock
  /var/lib/openframe-spotify-soloist/bin/soloist <arguments>
```

Host `LD_PRELOAD` and `LD_LIBRARY_PATH` are cleared before exec; the ARM loader
preloads the ARMhf shim and resolves the isolated ARMhf runtime. Soloist
is passed directly to the ARM loader: no guest `execve` asks the i386 host
kernel to execute an ARM ELF. The package conflicts with `qemu-user-binfmt`,
so ARM execution never depends on a system-wide binfmt registration.

The credential interposer is a separate ARMhf preload library listed before
the Pulse shim. It is the only code that translates the transient credential
file into guest Soloist arguments. It rejects multiline, oversized or duplicate
credentials and exits with status 78 before Soloist main if the file is absent
or invalid.

To compare the stored value against a fresh copy without displaying it, run:

```sh
sudo of-spotify-soloist key-info
```

This reports only the normalized byte length and the first 12 hexadecimal
characters of its SHA-256 digest. The prefix is for copy/paste diagnostics,
not an authentication credential. Invalid NULs or embedded line breaks are
reported without printing file content.

Versions through 26.12.18 placed the API key directly in the host `qemu-arm`
command line. Any key used with one of those versions must be treated as
exposed: revoke/rotate it at the provider, then run
`sudo of-spotify-soloist set-api-key` with the replacement before restarting.

The service runs one Soloist/QEMU process plus the small native host audio
helper, both with access to the `audio` group. It does not start PulseAudio,
PipeWire, a sink router or ffmpeg.

## Footprint

The rebuilt Pulse shim remains small and the i386 audio helper uses the
existing `aplay` executable rather than adding a Pulse or GStreamer runtime.
The official ARM32 Soloist currently installs at roughly 28 MiB.
The private QEMU component takes the one 12,544,120-byte statically linked
`qemu-arm` binary from Debian's i386
`qemu-user 1:10.0.13+ds-0+deb13u1` package. Its package metadata enforces a
40 MiB installed-size ceiling; the verified private package is 12,282 KiB
(12.0 MiB). It records the exact source and archive checksum. The same
`qemu-user` package would install all user-mode targets for 199,527 KiB, so
the private ARM-only split saves 187,245 KiB (182.9 MiB).
The private ARMhf runtime carries only apt-resolved ALSA, glibc, GCC and
atomic libraries; every exact Debian package, version and archive checksum is
recorded in the runtime package.

Using the shim avoids PulseAudio's daemon, utility set, GStreamer/FFmpeg path
and network/monitor relay altogether. The only additional audio process is a
tiny host bridge supervising `aplay`.

## Update and expiry

Spotify Soloist builds expire about 90 days after their build timestamp.
Refresh it with:

```sh
sudo of-spotify-soloist update
```

The manual update downloads and validates before stopping a running service.
Only after the candidate is ready does it atomically replace the binary,
keep one `.bak`, and restart the service if it was active.

`sudo of-spotify-soloist status` reports key presence, Soloist's own version
output, quality cap, verbose setting and systemd state without printing the key.
`sudo of-spotify-soloist test` checks QEMU, loader, ARM architecture and shim
loading startup. A trusted
official local archive can be checked and installed with
`sudo of-spotify-soloist install-binary /path/to/archive`.

## Startup audio quality

The official Soloist binary has no bitrate, quality or lossless CLI option and
no equivalent control/WebSocket command. It does contain the desktop engine's
quality preference keys and reads its `settings/prefs` store at startup. The
package therefore applies a persistent device-side cap there before every
launch:

```sh
sudo of-spotify-soloist set-quality low
```

`low` (the default) is the least CPU/network-intensive tier, `normal`, `high`
and `very-high` are the progressively higher engine enumerations. The package
also writes the corresponding sync preference and permits Spotify's automatic
downshift. This selects a tier, not an absolute codec or guaranteed bitrate:
availability, region and subscription policy still control whether Spotify
serves a Vorbis, AAC or lossless file. For a Joggler/OpenFrame 1, keep `low`
unless testing shows enough CPU and network headroom for a higher tier.

These are Soloist's internal startup prefs rather than a documented public API.
The helper preserves unrelated global and per-user prefs and rewrites only its
five managed keys atomically. Avoid editing Connect protobuf/capability traffic;
that risks an invalid session and is not how the package forces its policy.

## Verbose logging

Soloist 2.0 documents one diagnostic option: `-v` / `--verbose`. It does not
document `--debug`, a selectable log level, tracing, or a verbosity environment
variable. Enable its supported verbose path with:

```sh
sudo of-spotify-soloist set-verbose on
sudo journalctl -u openframe-spotify-soloist.service -f
```

Disable it after diagnosis:

```sh
sudo of-spotify-soloist set-verbose off
```

The operator commands write `OF_SOLOIST_VERBOSE=0` or `1` and
`OF_SOLOIST_QUALITY=low|normal|high|very-high` to the root-owned mode-0600
`/etc/openframe-spotify-soloist/service.env`, and the unit reads it through
systemd `EnvironmentFile`. The file contains no credential. A temporary drop-in
can also set `Environment=OF_SOLOIST_VERBOSE=1`, but the operator command keeps
the setting inspectable and avoids unrelated unit overrides.

Verbose output can include account/device identifiers, Spotify track/context
URIs, network/backend errors and session state. Treat an unredacted journal as
sensitive even though the package does not print the API key. Capture only a
short interval, keep the file mode 0600, and do not post it publicly:

```sh
sudo sh -c 'umask 077; journalctl -u openframe-spotify-soloist.service --since "-10 min" > /root/soloist-debug.log'
```

## Duplicate ZeroConf login guard

The guest preload observes complete Spotify ZeroConf HTTP requests. If a
second `addUser` has the same URL-decoded `userName` while the first login is
pending or has received a status-101 response, it returns the protocol's normal
success JSON to the client without delivering a second takeover request to
Soloist. A different username, `resetUsers`, an incomplete request, or any
request missing required addUser fields passes through unchanged.

The service also derives the logged-in username from Soloist's own output and
keeps only that username in a mode-0600 runtime file. The guest guard reads it
before each ZeroConf decision, so an accepted login remains suppressed after
the 60-second pending window. Logout, login failure, service exit and
`resetUsers` remove the runtime state. Credential blobs, client keys, tokens and
login IDs are never logged or persisted by the guard. A failed ZeroConf response
clears the pending state; a different username passes through.

If Soloist answers `action=getInfo` with an empty `activeUser`, the interposer
fills that field from the same verified runtime state when a complete HTTP
response is observed. It updates `Content-Length` and reports only the field
state and whether a fill was applied in verbose diagnostics; usernames and
credentials are not included.

If a running build exits with status 10 (expired), the service performs one
automatic refresh. It records that exact binary hash before the attempt; if
the CDN still serves the same expired build, later service starts do not
repeat the download until a manual update or a changed binary. Package
upgrades preserve the operator's binary and key. The separate shim and ARM
runtime change only with package updates.

## Troubleshooting

- `API key: missing`: run `sudo of-spotify-soloist set-api-key`.
- `Soloist binary: will be acquired automatically`: set the API key and start
  the service, or run `sudo of-spotify-soloist update`.
- First download failure: inspect the journal for the `soloist-acquire` error.
  The service retries at one-minute intervals with a five-start/15-minute
  systemd limit, so a network or CDN outage does not hammer the endpoint.
- `not a little-endian hard-float ARM32 ELF`: the ARMhf archive is required, not
  x86_64 or arm64.
- `shim ... is not a hard-float ARM32 ELF`: reinstall the package; the QEMU guest and
  shim architectures must both be ARM hard-float.
- Loader/runtime failure: reinstall
  `openframe-spotify-soloist-armhf-runtime` and run the package test command.
- Missing private QEMU: reinstall `openframe-spotify-soloist-qemu-arm`.
- Host audio bridge or ALSA open/rate failure: the selected Settings, Audio output must be usable
  through ALSA `default`; inspect the selected mode and device holders with
  `of-audio status` and `aplay -L`, then test with `aplay -D default`. A `direct=yes`
  DAC is intentionally exclusive; another service holding its PCM will produce
  an open/busy failure. Stop that holder before retesting, for example
  `sudo systemctl stop squeezelite.service`, without treating that as a
  permanent Soloist fix. Mixed `dmix` output supports concurrent players.
- Enable verbose Soloist, APULSE/ALSA and getInfo diagnostics, then follow the
  journal:

  ```sh
  sudo of-spotify-soloist set-verbose on
  journalctl -u openframe-spotify-soloist.service
  ```

  The package enables `APULSE_DIAG=1` for this verbose run. Diagnostic lines do
  not print the API key, ZeroConf credentials, or the active username. Disable
  verbose mode with `sudo of-spotify-soloist set-verbose off` after diagnosis.
- A newer Soloist that fails to find a Pulse symbol is an ABI change, not an
  OpenFrame ALSA issue. Keep the prior binary rollback and update the pinned
  shim only after revalidation of Soloist's symbol list.

## Removal

```sh
sudo apt remove openframe-spotify-soloist
```

Removal stops/disables the service while retaining the operator-acquired
binary, `.bak`, staging data and protected key for reinstall. Purge erases
them:

```sh
sudo apt purge openframe-spotify-soloist
sudo apt purge qemu-user
sudo apt autoremove
```

The first command erases the Soloist binary, staging data and key. The separate
private QEMU and ARMhf runtime packages are then removed by `autoremove`.
Purging the obsolete full `qemu-user` package reclaims its 199.5 MiB footprint
on devices that installed an earlier add-on build.
