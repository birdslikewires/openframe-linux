#!/bin/bash
# test_vanilla.sh: 'of-settings vanilla' (overlay-debian-trixie/usr/lib/openframe/vanilla), on a
# stand-in OpenFrame built from this repository's own packages (package/build.sh), with stand-ins
# for Sprite, its ping and an app, and Debian's real Plymouth and unattended-upgrades. A dry run
# changes nothing; the real one leaves openframe-scripts whole and plain Debian around it: Sprite,
# openframe-sprite-support, the app, Plymouth and unattended-upgrades purged with what only they
# needed, Sprite's user, settings files and the image copy gone, the last ping sent, and the
# owner's files kept. Asked again, it says it's done already. In an i386 Debian Trixie container
# (Docker) unless it's root in one:
#   bash tests/test_vanilla.sh
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
if [ "$(id -u)" -ne 0 ] || [ ! -e /.dockerenv ]; then
	# (Docker's default seccomp filter on GitHub's runners stops i386 programs looking up names.)
	exec docker run --rm --security-opt seccomp=unconfined --platform linux/386 -v "$HERE:/src:ro" \
		i386/debian:trixie bash /src/tests/test_vanilla.sh
fi
FAILS=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; [ -n "${2:-}" ] && sed 's/^/       /' <<< "$2" | tail -15; FAILS=$((FAILS + 1)); }
check() { if eval "$2"; then ok "$1"; else bad "$1" "${3:-}"; fi; }
installed() { dpkg-query -W -f='${db:Status-Abbrev}' "$1" 2>/dev/null | grep -q '^.i'; }
known() { dpkg-query -W "$1" > /dev/null 2>&1; }
export DEBIAN_FRONTEND=noninteractive
O=/src/overlay-debian-trixie
W=$(mktemp -d)

apt-get -qq --error-on=any update > /dev/null || { echo "FAIL apt-get update (no network?)"; exit 1; }

# The packages: this repository's two, and stand-ins for the rest.
cd /src && bash package/build.sh "$O" 26.12.99 "$W" > /dev/null || { echo "FAIL package/build.sh"; exit 1; }
cd "$W"
stub() { # stub <name> <depends> [<file> <contents>]
	mkdir -p "$1/DEBIAN"
	printf 'Package: %s\nVersion: 1\nArchitecture: all\nMaintainer: test <t@t>\nDescription: stand-in\n' "$1" > "$1/DEBIAN/control"
	[ -n "$2" ] && echo "Depends: $2" >> "$1/DEBIAN/control"
	if [ -n "${3:-}" ]; then mkdir -p "$1/${3%/*}"; printf '%s\n' "$4" > "$1/$3"; chmod 755 "$1/$3"; fi
	dpkg-deb -b --root-owner-group "$1" "$1.deb" > /dev/null
}
stub openframe-resampler ""
# Sprite's ping as a stand-in that says what it was asked; x11-xkb-utils for what only Sprite needs.
stub openframe-sprite "openframe-sprite-support, x11-xkb-utils" opt/sprite/libexec/sprite-ping \
	'#!/bin/sh
# (event=vanilla)
echo "$*" >> /tmp/pinged'
stub ofapp-demo "openframe-sprite"
# An app a power cut caught being set up (its postinst fails, so it's left half-configured).
stub ofapp-half "openframe-sprite"
printf '#!/bin/sh\nexit 1\n' > ofapp-half/DEBIAN/postinst && chmod 755 ofapp-half/DEBIAN/postinst
dpkg-deb -b --root-owner-group ofapp-half ofapp-half.deb > /dev/null
# As an image build has it: the overlay's copy of our Plymouth initramfs hook in place before any
# package, and Plymouth installed only after openframe-scripts (with openframe-sprite-support).
mkdir -p /usr/share/initramfs-tools/hooks
cp "$O/usr/share/initramfs-tools/hooks/plymouth" /usr/share/initramfs-tools/hooks/plymouth
apt-get -qq install -y ./openframe-resampler.deb ./openframe-scripts_26.12.99_all.deb > "$W/install.log" 2>&1 ||
	{ bad "installing openframe-scripts" "$(cat "$W/install.log")"; exit 1; }
check "our hook isn't moved aside as if it were Debian's" '[ ! -e /usr/lib/openframe/plymouth-hook.distrib ]'
apt-get -qq install -y ./openframe-scripts_26.12.99_all.deb ./openframe-sprite-support_26.12.99_all.deb \
	./openframe-sprite.deb ./ofapp-demo.deb unattended-upgrades > "$W/install.log" 2>&1 ||
	{ bad "installing the stand-in OpenFrame" "$(cat "$W/install.log")"; exit 1; }
# What image builds and Sprite leave: the image copy and package list, Sprite's user and its
# apps' group with their data, the settings folder, the owner's files and a stick's backups.
mkdir -p /usr/lib/openframe/flash /var/lib/sprite/layout /var/lib/private/sprite-apps/demo /boot/settings \
	/media/internal/photos /var/lib/openframe-flash/backups/unit1 /etc/apt/keyrings
echo image > /usr/lib/openframe/flash/image.img.gz
echo list > /usr/lib/openframe/image-packages
groupadd -r sprite-apps && useradd -r -d /var/lib/sprite -G sprite-apps sprite
cp "$O"/boot/settings/*.txt /boot/settings/
sed -e 's/KERNVER/6.18.67-openframe/g' -e 's/ROOTDEV/LABEL=OF-ROOT/' -e 's/ROOTFST/ext4/' "$O/boot/grub.cfg" > /boot/grub.cfg
echo picture > /media/internal/photos/a.jpg
echo backup > /var/lib/openframe-flash/backups/unit1/mmc.img.gz
# (the apps list and key as the postinst puts them, should it have been skipped)
[ -e /etc/apt/sources.list.d/openframe-apps.list ] || bad "the support package's postinst adds the apps repository"

check "the stand-in starts with plymouth, python3-apt and cifs-utils" \
	'installed plymouth && installed python3-apt && installed cifs-utils'
check "openframe-sprite-support set the boot splash" '[ "$(plymouth-set-default-theme)" = openframe ]'
check "openframe-sprite-support rebuilds the initrd after choosing the splash" \
	'grep -qx "activate-noawait update-initramfs" /var/lib/dpkg/info/openframe-sprite-support.triggers'
check "Debian's Plymouth hook is the one moved aside, and ours runs it without looping" \
	'! grep -q "^REAL=" /usr/lib/openframe/plymouth-hook.distrib && timeout 20 /usr/share/initramfs-tools/hooks/plymouth prereqs > /dev/null'

# --- a dry run ---------------------------------------------------------------------------------
BEFORE=$(dpkg -l | md5sum)
DRY=$(of-settings vanilla --dry-run 2>&1)
check "a dry run lists what goes" 'grep -q openframe-sprite-support <<< "$DRY" && grep -q ofapp-demo <<< "$DRY" && grep -q interface.txt <<< "$DRY"' "$DRY"
check "a dry run changes nothing" '[ "$(dpkg -l | md5sum)" = "$BEFORE" ] && [ ! -e /tmp/pinged ] && [ -e /boot/settings/interface.txt ] && grep -qw quiet /boot/grub.cfg'
check "a dry run says the start-up messages will show" 'grep -q "start-up messages" <<< "$DRY"' "$DRY"

OUT=$(of-settings vanilla --yes --dry-run 2>&1)
check "a dry run asked for after --yes is still a dry run" '[ "$(dpkg -l | md5sum)" = "$BEFORE" ] && [ ! -e /tmp/pinged ]' "$OUT"
OUT=$(/usr/lib/openframe/vanilla --run 2>&1)
check "the work can't be started by hand, unasked" '[ "$(dpkg -l | md5sum)" = "$BEFORE" ] && grep -q "own use" <<< "$OUT"' "$OUT"

# --- asked with nobody to answer ---------------------------------------------------------------
OUT=$(of-settings vanilla < /dev/null 2>&1)
check "with nobody to answer, it stops" 'grep -q -- "--yes" <<< "$OUT" && installed openframe-sprite' "$OUT"

# --- the real one ------------------------------------------------------------------------------
dpkg -i ofapp-half.deb > /dev/null 2>&1
check "the half-set-up app is half-configured" 'dpkg -l ofapp-half | grep -q "^iF"' "$(dpkg -l ofapp-half | tail -1)"
OUT=$(OF_VANILLA_NO_REBOOT=1 of-settings vanilla --yes 2>&1)
echo "$OUT" > "$W/vanilla.log"
check "the last ping says vanilla" 'grep -qx vanilla /tmp/pinged' "$OUT"
for p in openframe-sprite openframe-sprite-support ofapp-demo ofapp-half plymouth unattended-upgrades python3-apt cifs-utils x11-xkb-utils; do
	check "$p is gone, settings and all" '! known '"$p" "$(dpkg -l "$p" 2>&1 | tail -1)"
done
check "openframe-scripts stays, whole" 'installed openframe-scripts && [ -z "$(dpkg --verify openframe-scripts 2>&1)" ]' "$(dpkg --verify openframe-scripts 2>&1)"
check "nothing of ours is left half-removed" '! dpkg -l | grep -q "^rc"' "$(dpkg -l | grep '^rc')"
check "of-update, of-flash and of-reset are gone" '[ ! -e /usr/local/sbin/of-update ] && [ ! -e /usr/local/sbin/of-flash ] && [ ! -e /usr/local/sbin/of-reset ]'
check "the Plymouth theme is gone" '[ ! -e /usr/share/plymouth/themes/openframe ]'
check "the image copy and package list are gone" '[ ! -e /usr/lib/openframe/flash ] && [ ! -e /usr/lib/openframe/image-packages ]'
check "the apps repository is gone" '[ ! -e /etc/apt/sources.list.d/openframe-apps.list ] && [ ! -e /etc/apt/keyrings/openframe-apps.gpg ] && [ ! -e /etc/apt/preferences.d/openframe-apps ]'
check "our apt settings for updates and media are gone" '[ ! -e /etc/apt/apt.conf.d/52openframe-updates ] && [ ! -e /etc/apt/apt.conf.d/52openframe-media ]'
check "Sprite's user and its apps' group are gone, with their data" \
	'! getent passwd sprite > /dev/null && ! getent group sprite-apps > /dev/null && [ ! -e /var/lib/sprite ] && [ ! -e /var/lib/private/sprite-apps ]'
check "the settings only Sprite used are gone" \
	'[ ! -e /boot/settings/interface.txt ] && [ ! -e /boot/settings/updates.txt ] && [ ! -e /boot/settings/shares.txt ] && [ ! -e /boot/settings/flash.txt ]'
check "the rest of the settings stay" \
	'[ -e /boot/settings/wifi.txt ] && [ -e /boot/settings/ssh.txt ] && [ -e /boot/settings/backlight.txt ] && [ -e /boot/settings/audio.txt ] && [ -e /boot/settings/name.txt ]'
check "the start-up messages show: quiet is off the linux line, the rest kept" \
	'grep -qE "^    linux /vmlinuz[^ ]* root=LABEL=OF-ROOT rootfstype=ext4 ro loglevel=3$" /boot/grub.cfg && grep -q "^    initrd /initrd.img-6.18.67-openframe$" /boot/grub.cfg' "$(cat /boot/grub.cfg)"
README=$(cat /boot/settings/README.txt)
check "the README lists only what's left" \
	'! grep -qE "(interface|updates|shares|flash)\.txt|on the screen" <<< "$README" && grep -q "wifi.txt" <<< "$README" && grep -q "ssh.txt" <<< "$README" && grep -q "explains itself inside\.$" <<< "$README"' "$README"
check "the owner's files stay" '[ "$(cat /media/internal/photos/a.jpg)" = picture ] && [ -e /var/lib/openframe-flash/backups/unit1/mmc.img.gz ]'
check "it's marked done" '[ -s /var/lib/openframe-scripts/vanilla ]'
check "what it did is in the log" 'grep -q "plain Debian" /var/lib/openframe-scripts/vanilla.log'

OUT=$(of-settings vanilla --yes 2>&1)
check "asked again, it says it's done already" 'grep -q "plain Debian already" <<< "$OUT"' "$OUT"

if [ "$FAILS" -ne 0 ]; then
	echo "$FAILS failed. The run said:"
	sed 's/^/  /' "$W/vanilla.log" | tail -40
	exit 1
fi
echo "All passed."
