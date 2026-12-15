#!/bin/bash
# Builds the two packages made from the overlay, both at the same version:
#   openframe-scripts           the OpenFrame as hardware: booting, power cuts, the screen,
#                               sound, the network and the settings folder. Every OpenFrame
#                               has it, including one turned into plain Debian
#                               ('of-settings vanilla').
#   openframe-sprite-support    what only Sprite and its apps use (SUPPORT, below). Sprite
#                               depends on it, and 'of-settings vanilla' removes it with Sprite.
# The second is the first's files moved across, so anything not listed in SUPPORT stays in
# openframe-scripts. Run from the repository's root:
#   bash package/build.sh <overlay dir> <version> <output folder>
# (package.yml does, for each overlay; it's also handy for a local build to try on a unit.)

set -eu

overlay_dir=${1%/}/
version=$2
out=$3

# What moves to openframe-sprite-support, as paths in the package. A folder moves whole.
SUPPORT=(
  # Automatic updates, and Sprite's Updates tab
  usr/local/sbin/of-update usr/lib/openframe/of-update-apt
  usr/lib/systemd/system/of-update@.service usr/lib/systemd/system/of-update-night.timer
  usr/lib/systemd/system/of-update-catchup.timer usr/lib/systemd/system/of-update-schedule.service
  etc/apt/apt.conf.d/52openframe-updates usr/lib/openframe/settings/updates.txt
  # The owner's media (/media/internal) and music (/media/music), and apps writing to USB drives
  usr/lib/openframe/media usr/lib/openframe/media-quota usr/lib/openframe/music-mount usr/lib/openframe/usb-write
  usr/lib/systemd/system/of-media.service usr/lib/systemd/system/of-media-limit.service
  usr/lib/systemd/system/of-media-limit.timer usr/lib/systemd/system/of-media-merge.service
  usr/lib/systemd/system/of-media-merge.timer usr/lib/systemd/system/of-music-shares.service
  usr/lib/systemd/system/of-music-shares.timer usr/lib/systemd/system/of-music-tidy.service
  usr/lib/systemd/system/of-music-usb@.service usr/lib/systemd/system/of-usb-write.socket
  usr/lib/systemd/system/of-usb-write@.service usr/lib/udev/rules.d/70-of-music.rules
  etc/apt/apt.conf.d/52openframe-media usr/lib/openframe/settings/shares.txt
  # OpenFrame Flash, which installs this system onto the internal memory
  usr/local/sbin/of-flash usr/lib/openframe/flash usr/lib/systemd/system/of-flash.service
  # Reinstalling from a USB stick when the internal memory is damaged past mending, and the apps back after
  usr/lib/openframe/recover usr/lib/openframe/restore usr/lib/systemd/system/of-restore.service
  usr/lib/systemd/system/getty@tty1.service.d usr/lib/openframe/settings/flash.txt
  # Erasing for the next owner (Settings, About)
  usr/local/sbin/of-reset
  # The boot splash, the firmware's bird carried on until Sprite fades in
  usr/share/plymouth/themes/openframe
  # The apps repository (the Shop): its key and its pin
  usr/share/keyrings/openframe-apps.gpg etc/apt/preferences.d/openframe-apps
  # Sprite's own settings file's template
  usr/lib/openframe/settings/interface.txt
)

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
PKG=$work/openframe-scripts
SPKG=$work/openframe-sprite-support

mkdir -p "${PKG}/DEBIAN" "${PKG}/usr/local/bin" "${PKG}/usr/local/sbin"
cp "${overlay_dir}usr/local/bin/of-"* "${PKG}/usr/local/bin/" 2>/dev/null || true
cp "${overlay_dir}usr/local/sbin/of-"* "${PKG}/usr/local/sbin/" 2>/dev/null || true
chmod 755 "${PKG}/usr/local/bin/"of-* "${PKG}/usr/local/sbin/"of-*
# readlightsensor: reads the light sensor's kernel driver. It replaces Andrew de
# Quincey's tool, which older images had at this path.
if [ -f "${overlay_dir}usr/local/bin/readlightsensor" ]; then
  install -m 755 "${overlay_dir}usr/local/bin/readlightsensor" "${PKG}/usr/local/bin/"
fi

# Kernel hooks: the kernel package runs /usr/share/kernel/*.d as well as /etc/kernel/*.d.
mkdir -p "${PKG}/usr/share/kernel/preinst.d" "${PKG}/usr/share/kernel/postinst.d"
cp "${overlay_dir}usr/share/kernel/preinst.d/"* "${PKG}/usr/share/kernel/preinst.d/"
cp "${overlay_dir}usr/share/kernel/postinst.d/"* "${PKG}/usr/share/kernel/postinst.d/"
chmod 755 "${PKG}/usr/share/kernel/preinst.d/"* "${PKG}/usr/share/kernel/postinst.d/"*

# Firmware the built-in drivers list but Debian doesn't ship yet (without it, every
# initramfs rebuild warns "Possible missing firmware"), and the brcmsmac firmware
# for the OpenFrame 2's BCM43225 Wi-Fi (96 KB, where Debian's firmware-brcm80211 is
# 18 MB), each with its licence. The updates directory doesn't clash with Debian's
# firmware packages.
if [ -d "${overlay_dir}usr/lib/firmware/updates" ]; then
  mkdir -p "${PKG}/usr/lib/firmware"
  cp -R "${overlay_dir}usr/lib/firmware/updates" "${PKG}/usr/lib/firmware/"
  find "${PKG}/usr/lib/firmware" -type d -exec chmod 755 {} +
  find "${PKG}/usr/lib/firmware" -type f -exec chmod 644 {} +
fi

# udev rules the scripts rely on (70-of-eth0-up.rules runs of-netplan --early).
if [ -d "${overlay_dir}usr/lib/udev/rules.d" ]; then
  mkdir -p "${PKG}/usr/lib/udev/rules.d"
  install -m 644 "${overlay_dir}usr/lib/udev/rules.d/"*.rules "${PKG}/usr/lib/udev/rules.d/"
fi

# udev hardware database entries (the touchscreen's calibration). udev's own
# trigger rebuilds hwdb.bin when a package changes them.
if [ -d "${overlay_dir}usr/lib/udev/hwdb.d" ]; then
  mkdir -p "${PKG}/usr/lib/udev/hwdb.d"
  install -m 644 "${overlay_dir}usr/lib/udev/hwdb.d/"*.hwdb "${PKG}/usr/lib/udev/hwdb.d/"
fi

# The key the OpenFrame apt repositories are signed with (the postinst keeps
# each repository's keyring in /etc/apt/keyrings to it).
if [ -d "${overlay_dir}usr/share/keyrings" ]; then
  mkdir -p "${PKG}/usr/share/keyrings"
  install -m 644 "${overlay_dir}usr/share/keyrings/"*.gpg "${PKG}/usr/share/keyrings/"
fi

# BlwMac.efi, which of-bootnsh copies to /boot on BirdsLikeWires firmware.
if [ -d "${overlay_dir}usr/lib/openframe" ]; then
  mkdir -p "${PKG}/usr/lib/openframe"
  for f in "${overlay_dir}usr/lib/openframe/"*; do
    if [ -d "$f" ]; then
      # A folder of its own, one level deep: flash/ (OpenFrame Flash).
      mkdir -p "${PKG}/usr/lib/openframe/${f##*/}"
      for g in "$f"/*; do
        [ -x "$g" ] && mode=755 || mode=644
        install -m "$mode" "$g" "${PKG}/usr/lib/openframe/${f##*/}/"
      done
      continue
    fi
    [ -x "$f" ] && mode=755 || mode=644
    install -m "$mode" "$f" "${PKG}/usr/lib/openframe/"
  done
fi

# initramfs-tools settings for a small initrd: only the modules the root
# filesystem needs (MODULES=list), and no udev hardware database. The trigger
# has initramfs-tools rebuild the initrd once the package is installed.
if [ -d "${overlay_dir}usr/share/initramfs-tools" ]; then
  mkdir -p "${PKG}/usr/share/initramfs-tools"
  cp -R "${overlay_dir}usr/share/initramfs-tools/." "${PKG}/usr/share/initramfs-tools/"
  find "${PKG}/usr/share/initramfs-tools" -type d -exec chmod 755 {} +
  find "${PKG}/usr/share/initramfs-tools" -type f -exec chmod 644 {} +
  chmod 755 "${PKG}/usr/share/initramfs-tools/hooks/"*
  # (the initrd's own scripts too: mkinitramfs runs only those that are executable)
  find "${PKG}/usr/share/initramfs-tools/scripts" -type f -exec chmod 755 {} +
  install -m 644 package/triggers "${PKG}/DEBIAN/triggers"
fi

# Power-cut hardening: the service that finishes interrupted package operations,
# a shorter writeback delay, and the dpkg hook that makes the read-only /boot
# writable while dpkg runs (a conffile, so local changes are kept).
if [ -d "${overlay_dir}usr/lib/systemd/system" ]; then
  mkdir -p "${PKG}/usr/lib/systemd/system"
  install -m 644 "${overlay_dir}usr/lib/systemd/system/"*.service "${PKG}/usr/lib/systemd/system/"
  # and their timers (of-update's) and sockets (usb-write's)
  for unit in "${overlay_dir}usr/lib/systemd/system/"*.timer "${overlay_dir}usr/lib/systemd/system/"*.socket; do
    [ -f "$unit" ] && install -m 644 "$unit" "${PKG}/usr/lib/systemd/system/"
  done
  # Drop-ins for units other things create (xinit.service.d, ...).
  for dropin in "${overlay_dir}usr/lib/systemd/system/"*.service.d; do
    [ -d "$dropin" ] || continue
    mkdir -p "${PKG}/usr/lib/systemd/system/${dropin##*/}"
    install -m 644 "$dropin/"*.conf "${PKG}/usr/lib/systemd/system/${dropin##*/}/"
  done
fi
if [ -d "${overlay_dir}usr/lib/systemd/timesyncd.conf.d" ]; then
  mkdir -p "${PKG}/usr/lib/systemd/timesyncd.conf.d"
  install -m 644 "${overlay_dir}usr/lib/systemd/timesyncd.conf.d/"*.conf "${PKG}/usr/lib/systemd/timesyncd.conf.d/"
fi
if [ -d "${overlay_dir}usr/lib/sysctl.d" ]; then
  mkdir -p "${PKG}/usr/lib/sysctl.d"
  install -m 644 "${overlay_dir}usr/lib/sysctl.d/"*.conf "${PKG}/usr/lib/sysctl.d/"
fi
# The display driver loaded early, and the boot splash (the firmware's bird)
if [ -d "${overlay_dir}usr/lib/modules-load.d" ]; then
  mkdir -p "${PKG}/usr/lib/modules-load.d"
  install -m 644 "${overlay_dir}usr/lib/modules-load.d/"*.conf "${PKG}/usr/lib/modules-load.d/"
fi
if [ -d "${overlay_dir}usr/share/plymouth/themes" ]; then
  for theme in "${overlay_dir}usr/share/plymouth/themes/"*/; do
    mkdir -p "${PKG}/usr/share/plymouth/themes/$(basename "$theme")"
    install -m 644 "$theme"* "${PKG}/usr/share/plymouth/themes/$(basename "$theme")/"
  done
fi
# dpkg, apt and lm-sensors settings, as conffiles so local changes are kept: the
# /boot hook (openframe-boot), no translated messages (openframe-nolocale), no
# firmware for drivers our kernel doesn't build (openframe-unused-firmware), apt's
# small lists and caches (50openframe-slim), automatic updates (52openframe-updates),
# the media folder's limit after apt runs (52openframe-media), names for the temperature
# readings (sensors.d/openframe.conf), and the apps repository's pin
# (preferences.d/openframe-apps: ofapp-* only). Images get the same files from the
# overlay, so dpkg finds them identical and doesn't ask.
: > "${PKG}/DEBIAN/conffiles"
for conf in etc/dpkg/dpkg.cfg.d/openframe-boot etc/dpkg/dpkg.cfg.d/openframe-nolocale \
            etc/dpkg/dpkg.cfg.d/openframe-unused-firmware etc/dpkg/dpkg.cfg.d/openframe-hwdb-names \
            etc/apt/apt.conf.d/50openframe-slim etc/apt/apt.conf.d/52openframe-updates \
            etc/apt/apt.conf.d/52openframe-media \
            etc/sensors.d/openframe.conf etc/apt/preferences.d/openframe-apps; do
  [ -f "${overlay_dir}${conf}" ] || continue
  mkdir -p "${PKG}/${conf%/*}"
  install -m 644 "${overlay_dir}${conf}" "${PKG}/${conf}"
  echo "/${conf}" >> "${PKG}/DEBIAN/conffiles"
done

# The settings files new images have in the boot volume's settings folder, kept in the
# package too as templates for what writes one where there's none (of-netplan, of-audio and
# openframe-sprite-support's postinst, say).
for f in "${overlay_dir}"boot/settings/*.txt; do
  [ -f "$f" ] || continue
  mkdir -p "${PKG}/usr/lib/openframe/settings"
  install -m 644 "$f" "${PKG}/usr/lib/openframe/settings/${f##*/}"
done

install -m 755 package/postinst "${PKG}/DEBIAN/postinst"
# The preinst moves Debian's plymouth initramfs hook aside for ours (a dpkg
# diversion), and the postrm puts it back.
install -m 755 package/preinst "${PKG}/DEBIAN/preinst"
install -m 755 package/postrm "${PKG}/DEBIAN/postrm"

# openframe-sprite-support: SUPPORT moved across, with its conffiles and maintainer scripts.
mkdir -p "$SPKG/DEBIAN"
: > "$SPKG/DEBIAN/conffiles"
for p in "${SUPPORT[@]}"; do
  [ -e "$PKG/$p" ] || { echo "$p isn't in the package: SUPPORT needs updating." >&2; exit 1; }
  mkdir -p "$SPKG/${p%/*}"
  mv "$PKG/$p" "$SPKG/$p"
  if grep -qx "/$p" "$PKG/DEBIAN/conffiles"; then
    echo "/$p" >> "$SPKG/DEBIAN/conffiles"
    sed -i "\\#^/$p\$#d" "$PKG/DEBIAN/conffiles"
  fi
done
find "$PKG" -depth -type d -empty -delete
for f in postinst prerm postrm; do install -m 755 "package/sprite-support/$f" "$SPKG/DEBIAN/$f"; done
# The initrd is rebuilt after the postinst has chosen the splash theme, and again on removal, so
# the bird goes in and comes out with the package (Plymouth's own rebuild runs before the theme's set).
install -m 644 package/sprite-support/triggers "$SPKG/DEBIAN/triggers"

cat > "$PKG/DEBIAN/control" <<CONTROL
Package: openframe-scripts
Version: $version
Architecture: all
Section: admin
Priority: optional
Maintainer: OpenFrame <andy@dvsn.net>
Depends: bash, dosfstools, e2fsprogs, yq, openframe-resampler, dbus-broker, hostapd, iw, python3
Description: OpenFrame management scripts
 Scripts for managing OpenFrame devices: booting, power cuts, the screen, sound, the
 network and the settings folder on OF-BOOT.
CONTROL

cat > "$SPKG/DEBIAN/control" <<CONTROL
Package: openframe-sprite-support
Version: $version
Architecture: all
Section: admin
Priority: optional
Maintainer: OpenFrame <andy@dvsn.net>
Depends: openframe-scripts (= $version), plymouth, python3-apt, cifs-utils, curl
Replaces: openframe-scripts (<< $version)
Breaks: openframe-scripts (<< $version)
Description: OpenFrame scripts for Sprite, the touch shell
 The parts of the OpenFrame scripts that only Sprite and its apps use: automatic updates,
 the owner's media and music folders, OpenFrame Flash, erasing for the next owner, the
 boot splash and the apps repository. Sprite depends on it. Removing both
 ('of-settings vanilla') leaves plain Debian on OpenFrame hardware.
CONTROL

mkdir -p "$out"
for p in "$PKG" "$SPKG"; do
  dpkg-deb --build --root-owner-group "$p" "$out/${p##*/}_${version}_all.deb" > /dev/null
  ls -l "$out/${p##*/}_${version}_all.deb"
done
