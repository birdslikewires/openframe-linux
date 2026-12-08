#!/usr/bin/env bash

# 00-of-prep.sh v26.11.3 (22nd November 2026)
#  Set up the basics.

#set -x
set -e


OPENFRAMEUSER="of"


### Packages

echo
echo "=== Packages ========================================"
echo
sleep 2

apt-get update
DEBIAN_FRONTEND=noninteractive apt-get -y dist-upgrade

# Additions. Nothing here pulls in perl (about 44 MB with its modules): perl-base, which
# the system needs anyway, is enough for our scripts. i2c-tools and the perl SSL libraries
# left the list for that reason (November 2026); 'apt install i2c-tools' brings it back.
# Nor the locales package (C.UTF-8 is built into libc), wget (curl does the same),
# e2fsck-static or pango and its fonts: gone too, about 31 MB. mpg321 plays as mpg123 (an
# alternative): Debian's mpg123 brought PulseAudio, PortAudio, JACK, NAS and OpenAL for outputs
# nobody uses here, about 12 MB against 0.4.
APT_SYSTEM="acpi bash-completion bc ca-certificates cloud-guest-utils curl dosfstools e2fsprogs exfatprogs firmware-realtek htop initramfs-tools inotify-tools libbsd0 libdaemon0 libedit2 liblockfile-bin liblockfile1 lm-sensors lockfile-progs lsb-release nano net-tools netplan.io openssl pciutils psmisc sudo systemd-resolved systemd-timesyncd usbutils usb-modeswitch usb-modeswitch-data unzip uuid wpasupplicant wireless-regdb wireless-tools yq zram-tools zstd"
APT_AUDIO="alsa-utils libmad0 libvorbisidec1 libsoxr0 mpg321"
# libpam-systemd gives each login its own session, so SSH connections are closed cleanly at poweroff.
APT_SSH="ssh openssh-server libpam-systemd"

# Removals. ifupdown comes with debootstrap, but netplan and systemd-networkd configure the
# network; its networking.service only cost 1.8 s of every boot.
APT_REM_SYSTEM="ifupdown"

# Make Changes
[[ "$APT_REM_SYSTEM" != "" ]] && apt-get remove -y --purge $APT_REM_SYSTEM
echo
apt-get autoremove -y
echo
apt-get install -y $APT_SYSTEM $APT_AUDIO $APT_SSH


### Tweaks and Permissions

echo
echo "=== Tweaks and Permissions =========================="
echo
sleep 2

# C.UTF-8 is built into libc: nothing to generate, and no locales package for update-locale
echo "Setting the C.UTF-8 locale..."
echo
echo "LANG=C.UTF-8" > /etc/default/locale
mv /etc/localtime /etc/localtime.dist
ln -s /usr/share/zoneinfo/UTC /etc/localtime
echo

echo "Configuring Zram swap..."
sed -i 's/^#\?ALGO=.*/ALGO=lzo-rle/' /etc/default/zramswap
sed -i 's/^#\?PERCENT=.*/PERCENT=100/' /etc/default/zramswap
echo

if [ "$OPENFRAMEUSER" != "root" ]; then

	echo "Creating '$OPENFRAMEUSER' user and setting policy..."
	# No password ('*' matches none): each unit's owner sets one, in OF-BOOT/settings/ssh.txt
	# or sprite's Settings; every unit used to have the same one, 'joggler'. Key logins work
	# without one, and sudo needs none (/etc/sudoers.d/of-nopasswd): this is the person's
	# account, and nothing runs as it unless someone's logged in (sprite has a user of its own).
	useradd -m -p '*' -s /bin/bash $OPENFRAMEUSER
	addgroup admin
	adduser $OPENFRAMEUSER adm
	adduser $OPENFRAMEUSER admin
	adduser $OPENFRAMEUSER audio
	adduser $OPENFRAMEUSER sudo
	adduser $OPENFRAMEUSER tty
	adduser $OPENFRAMEUSER users
	adduser $OPENFRAMEUSER video
	HOMEPATH="/home/$OPENFRAMEUSER"
	echo

else

	# No password here either (as above); a key in ssh.txt is the way in.
	usermod -p '*' root
	HOMEPATH="/root"

fi

echo "Setting terminal preferences..."
# Colour terminal for all!
for f in `find / -iname *bashrc 2>/dev/null`; do
	sed -i 's/#force_color_prompt=yes/force_color_prompt=yes/' $f
done

# Sets the chassis type.
echo "CHASSIS=embedded" > /etc/machine-info

# Allows clearing of tty1 when IP address is updated.
sed -i 's/\-\-noreset \-\-noclear //g' /usr/lib/systemd/system/getty@.service

echo

# Plain old-fashioned deletions.
#echo "Removing unnecessary components..."
#rm -v /etc/update-motd.d/*
#echo

echo "Ensure correct permissions..."
[[ "$OPENFRAMEUSER" != "root" ]] && chown -R $OPENFRAMEUSER:$OPENFRAMEUSER $HOMEPATH $HOMEPATH/.*
chown root:root /home
chmod +s /bin/ping /bin/ping6 /bin/su /usr/bin/sudo
chown -R root:root /etc/sudoers.d
chmod -R 440 /etc/sudoers.d/*
chown root:root /usr/local/bin/*
chown root:root /usr/local/sbin/*
chmod 755 /usr/local/bin/*
chmod 755 /usr/local/sbin/*
chmod +x /usr/share/kernel/preinst.d/openframe-boot-prep
chmod +x /usr/share/kernel/postinst.d/openframe-grub-update
echo

echo "Enable systemd services..."
/bin/systemctl enable systemd-resolved.service
/bin/systemctl enable systemd-timesyncd.service
/bin/systemctl enable systemd-time-wait-sync.service
/bin/systemctl enable zramswap.service
# Each unit makes its own SSH host keys as it first starts (99-of-clean.sh removes the
# ones made here). Enabled here too, from this image's own copies of the units, in case
# the openframe-scripts this image gets is older than them.
/bin/systemctl enable of-ssh-keys.service of-ssh-keys-rsa.service
# OF-BOOT/settings/ssh.txt: the password and keys for logging in, applied at each start.
/bin/systemctl enable of-ssh-settings.service
# lm-sensors' own service runs 'sensors -s' at every boot (about 2 s here) to write
# limits from its config into the chips. We set none, and want nothing written to them.
/bin/systemctl disable lm-sensors.service
# Debian's wpa_supplicant.service is the D-Bus one, for NetworkManager. Netplan starts a
# wpa_supplicant of its own for each Wi-Fi interface it configures (netplan-wpa-wlan0),
# so this one only cost time at boot and 6 MB of memory.
/bin/systemctl disable wpa_supplicant.service
chmod +x /usr/local/sbin/of-*
chmod +x /usr/sbin/*
for f in `ls -1 /etc/systemd/system | grep 'of-' | grep '.service'`; do
  SERVICE=`echo $f | awk -F\.service {'print $1'}`
  /bin/systemctl enable $SERVICE
  echo "Enabled $SERVICE"
done
echo

echo "Disable SSH client locale forwarding..."
sed -i 's/^AcceptEnv LANG LC_\*/#AcceptEnv LANG LC_*/' /etc/ssh/sshd_config


### Kernel Installation

echo
echo "=== Kernel Installation ============================="
echo
sleep 2

echo "Configuring OpenFrame kernel repository..."
source /etc/os-release
mkdir -p /etc/apt/keyrings
# All the OpenFrame apt repositories are signed with the key in the overlay (and in the
# openframe-scripts package, which keeps these keyrings to it).
install -m 644 /usr/share/keyrings/openframe-apt.gpg /etc/apt/keyrings/openframe-kernel.gpg
KBRANCH=$(echo "${KERNEL_VERSION#v}" | cut -d. -f1-2)
echo "deb [signed-by=/etc/apt/keyrings/openframe-kernel.gpg] https://kernel.openbeak.net/ $VERSION_CODENAME $KBRANCH" \
  > /etc/apt/sources.list.d/openframe-kernel.list
# A build that installs from the repositories' testing suites (OF_TESTING, from build.yml):
# "kernel" for an image made with a kernel still in testing, "all" for a push build, which
# tests what was pushed. Only while building: the list goes again at the end, so the image
# takes released updates like any other (OF-BOOT/settings/test.txt makes a test unit).
TESTLIST=/etc/apt/sources.list.d/openframe-testing-build.list
: > "$TESTLIST"
# Adds repository $1's testing suite (component $3, keyring $2), if it has one yet: each
# repository's first publish to testing makes it, and apt fails on a suite that isn't there.
add_testing() {
	if curl -fsI "https://$1/dists/${VERSION_CODENAME}-testing/InRelease" >/dev/null 2>&1; then
		echo "deb [signed-by=/etc/apt/keyrings/$2.gpg] https://$1/ ${VERSION_CODENAME}-testing $3" >> "$TESTLIST"
	else
		echo "$1 has no testing suite yet: released packages only from there."
	fi
}
case "${OF_TESTING:-}" in
	kernel|all)
		echo "Installing from testing too (OF_TESTING=${OF_TESTING})..."
		add_testing kernel.openbeak.net openframe-kernel "$KBRANCH"
		;;
esac
apt-get update
echo

echo "Installing OpenFrame kernel..."
if [ -n "$KERNEL_VERSION" ]; then
	KBRANCH=$(echo "${KERNEL_VERSION#v}" | cut -d. -f1-2)
	# Pin the version so a stale repository fails the build rather than shipping the wrong kernel.
	apt-get install -y "linux-image-openframe-${KBRANCH}=${KERNEL_VERSION#v}"
else
	apt-get install -y 'linux-image-openframe-*'
fi
echo


### OpenFrame Scripts

echo
echo "=== OpenFrame Scripts ================================"
echo
sleep 2

echo "Configuring OpenFrame scripts repository..."
install -m 644 /usr/share/keyrings/openframe-apt.gpg /etc/apt/keyrings/openframe-linux.gpg
echo "deb [signed-by=/etc/apt/keyrings/openframe-linux.gpg] https://linux.openbeak.net/ $VERSION_CODENAME main" \
  > /etc/apt/sources.list.d/openframe-linux.list
apt-get update
echo

echo "Configuring OpenFrame firmware repository..."
install -m 644 /usr/share/keyrings/openframe-apt.gpg /etc/apt/keyrings/openframe-firmware.gpg
echo "deb [signed-by=/etc/apt/keyrings/openframe-firmware.gpg] https://firmware.openbeak.net/ $VERSION_CODENAME main" \
  > /etc/apt/sources.list.d/openframe-firmware.list
if [ "${OF_TESTING:-}" = all ]; then
	add_testing linux.openbeak.net openframe-linux main
	add_testing firmware.openbeak.net openframe-firmware main
fi
apt-get update
echo

echo "Installing OpenFrame scripts..."
apt-get install -y openframe-scripts
echo

# The firmware updater and the firmware release (openframe-firmware), for OpenFrame Flash
# (of-flash), which brings an OpenFrame 1's firmware up to date as it installs, offline.
# The package's postinst marks an update pending, which would flash the firmware as a
# new stick first starts. That's left to OpenFrame Flash, which marks it once it has
# backed the chip up; later releases of the package mark it as usual.
echo "Installing OpenFrame firmware updater..."
apt-get install -y openframe-firmware
rm -f /var/lib/openframe-firmware/pending
echo

# sprite, the touch shell (birdslikewires/openframe-sprite, published into the
# linux.openbeak.net repository by sprite.yml), and openframe-sprite-support, the scripts
# only it uses (automatic updates, the media folders, OpenFrame Flash, the boot splash with
# Plymouth, the apps repository), named as well as Sprite depends on it. Sprite's postinst
# takes tty1 from the login prompt, so the image starts into sprite; the login prompt is
# still there over SSH, and comes back on tty1 if sprite is removed or keeps failing.
# 'of-settings vanilla' removes both, for plain Debian.
echo "Installing sprite..."
apt-get install -y openframe-sprite openframe-sprite-support
echo

# The testing suites were for building only (see TESTLIST above).
rm -f "$TESTLIST"

exit 0
