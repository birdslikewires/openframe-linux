# Spotify Soloist directly on OpenFrame ALSA

This optional `openframe-spotify-soloist` package runs **one** Spotify Connect
target directly through the OpenFrame's configured ALSA output. The complete
audio path is:

```text
Spotify -> official ARM32 Soloist -> qemu-arm
        -> pinned ARMhf libpulse-to-ALSA shim -> ARMhf libasound
        -> /dev/snd -> /etc/asound.conf -> OpenFrame output
```

There is no PulseAudio or PipeWire daemon, LMS plugin, ffmpeg process, FIFO,
HTTP/audio relay or re-streamed network audio.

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
verifies the release archive, source revision, extracted ARMhf ELF and SHA-256
at build time. It installs the released ARMhf library plus its MIT licence.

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

   `openframe-spotify-soloist-armhf-runtime` is an exact-version dependency.
   At build time it resolves `libasound2t64:armhf`, glibc, GCC/atomic runtime
   packages and their transitive dependencies with Debian Trixie apt, records
   their versions/checksums/copyrights, then installs that ARMhf library tree in
   an isolated sysroot. `qemu-user` is a normal i386 Debian dependency.
3. Install the official Linux ARM32 Soloist. The proprietary executable is
   never downloaded or included in package construction:

   ```sh
   sudo of-spotify-soloist download
   ```

   For a trusted local official archive:

   ```sh
   sudo of-spotify-soloist install-binary /path/to/soloist_release_arm32.tar.gz
   ```

   The archive must contain exactly one top-level `soloist`, be a
   little-endian 32-bit ARM ELF, and run `soloist --version` through the
   isolated QEMU loader/shim before atomic replacement. One previous binary is
   retained as `soloist-armhf.previous`.
4. Enter the private API key:

   ```sh
   sudo of-spotify-soloist set-api-key
   ```

   Input is not echoed.    The key is stored in the root-owned mode-0600 conffile
   `/etc/openframe-spotify-soloist/api-key` and handed to the service as stdin.
      A tiny ARM guest launcher, inside the same qemu process, is the only code
      that reads stdin and appends Soloist's required `--api-key` argument. The
      host `qemu-arm` argv therefore never contains the key. The preloaded shim
      then overwrites the guest argument after loading and on the first Pulse API
      call. `API_KEY` is never an inherited environment variable.
5. The unit is enabled at package install. Its `Condition` checks skip startup
   until both key and binary exist; either installer command starts it once
   both are ready.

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
qemu-arm -L /usr/lib/openframe-spotify-soloist/armhf
  .../lib/ld-linux-armhf.so.3
  -E LD_PRELOAD=.../shim/libpulse.so.0
  -E LD_LIBRARY_PATH=.../usr/lib/arm-linux-gnueabihf
  /usr/lib/openframe-spotify-soloist/soloist-launcher
  /var/lib/openframe-spotify-soloist/soloist-armhf <arguments>
```

Host `LD_PRELOAD` and `LD_LIBRARY_PATH` are cleared before exec; the ARM loader
preloads the ARMhf shim and resolves the isolated ARMhf libasound tree. The
package conflicts with `qemu-user-binfmt`, so ARM execution never depends on a
system-wide binfmt registration.

The service runs one Soloist/QEMU process with access to the `audio` group. It
does not start PulseAudio, PipeWire, a sink router, ffmpeg or any second audio
process.

## Footprint

The pinned shim archive is 21,808 bytes and its installed `libpulse.so.0` is
45,044 bytes. The official ARM32 Soloist currently installs at roughly 28 MiB.
The main unavoidable platform cost is Debian's normal `qemu-user` i386 package,
currently about 35.5 MiB downloaded and 199.5 MiB installed because Debian
ships all user-mode targets in that package rather than a `qemu-arm` split.
The private ARMhf runtime carries only apt-resolved ALSA, glibc, GCC and atomic
libraries; every exact Debian package, version and archive checksum is recorded
in the runtime package.

Using the shim avoids PulseAudio's daemon, utility set, GStreamer/FFmpeg path
and network/monitor relay altogether. That keeps the audio-side overhead to
Soloist, QEMU and the 45 KB shim while preserving Debian-managed QEMU/runtime
updates.

## Update and expiry

Spotify Soloist builds expire about 90 days after their build timestamp.
Refresh it with:

```sh
sudo of-spotify-soloist download
```

`sudo of-spotify-soloist status` reports key presence, Soloist's own version
output and systemd state without printing the key. `sudo of-spotify-soloist
test` checks QEMU, loader, ARM architecture and shim loading startup.

Package upgrades preserve the operator's binary and key. The separate shim
and ARM runtime change only with package updates.

## Troubleshooting

- `API key: missing`: run `sudo of-spotify-soloist set-api-key`.
- `Soloist binary: missing`: run `download` or `install-binary`.
- `not a little-endian 32-bit ARM ELF`: the ARM32 archive is required, not
  x86_64 or arm64.
- `shim ... is not a 32-bit ARM ELF`: reinstall the package; the QEMU guest and
  shim architectures must both be ARM hard-float.
- Loader/libasound failure: reinstall
  `openframe-spotify-soloist-armhf-runtime` and run the package test command.
- ALSA open/rate failure: the selected Settings, Audio output must be usable
  through ALSA `default`; inspect `aplay -L` and test with `aplay -D default`.
- Enable one-run shim diagnostics with a systemd drop-in:

  ```sh
  sudo systemctl edit openframe-spotify-soloist.service
  # [Service]
  # Environment=APULSE_DIAG=1
  sudo systemctl restart openframe-spotify-soloist.service
  journalctl -u openframe-spotify-soloist.service
  ```

  Diagnostics are prefixed `soloist-shim:` and do not print the API key.
- A newer Soloist that fails to find a Pulse symbol is an ABI change, not an
  OpenFrame ALSA issue. Keep the prior binary rollback and update the pinned
  shim only after revalidation of Soloist's symbol list.

## Removal

```sh
sudo apt remove openframe-spotify-soloist
```

Removal stops/disables the service while retaining the operator binary and
protected key for reinstall. Purge erases both:

```sh
sudo apt purge openframe-spotify-soloist
```

The isolated ARMhf runtime is then removed by apt's normal
autoremove/factory-reset path.
