# Linux for OpenFrame

This repository builds Debian Trixie images with modern kernels for OpenFrame devices; notably the *OpenFrame 1,* which was sold in the UK as the **O2 Joggler**, and the *OpenFrame 2,* which were used under various guises for energy monitoring, home automation, and telephony purposes.

Image files are available on the [Releases](https://github.com/birdslikewires/openframe-linux/releases) page. Some older versions based on Bullseye and Bookworm are still available on [openbeak.net](https://openbeak.net/openframe/images/), alongside other resources, such as the original firmware images and EFI files.

All of the overlays and scripts used to create the image files are in this repo, with deprecated versions for earlier versions of Debian if we wander back through the commits.

Images start into the OpenFrame's touch [interface](https://github.com/birdslikewires/openframe-sprite): a home screen of apps and settings, with one app at a time full screen. It can open one app at startup instead, for an OpenFrame with a single job. The login prompt is still there over SSH, and comes back on the screen if the interface is removed (`sudo apt remove openframe-sprite`) or keeps failing.

### Plain Debian

For an OpenFrame that's a small Linux computer of your own, `sudo of-settings vanilla` turns it into plain Debian with a text console. Set a password for SSH in Settings on the screen (or in `OF-BOOT/settings/ssh.txt`), log in as `of`, and run it. It says what it's about to do and asks first. `sudo of-settings vanilla --dry-run` lists what would go without changing anything.

It removes the interface, its apps and everything only they use (the `openframe-sprite-support` package): the automatic updates, the photo and music folder services, OpenFrame Flash and its copy of the system, erasing for a new owner, the boot splash with Plymouth, and the apps repository. `unattended-upgrades` and anything else only those needed go too, and so do the settings files only the interface read. The hourly ping to openbeak.net goes with the interface, after one last message saying the unit has gone vanilla, so nobody expects to hear from it again.

What stays is everything that makes the hardware work, in `openframe-scripts`: booting straight into our kernel, the previous kernel kept to fall back on, the power-cut hardening, the screen and its automatic brightness, sound, Wi-Fi and Ethernet, SSH, and the settings folder on `OF-BOOT`. Our kernel and firmware keep coming through apt, whenever you run it. apt works as Debian ships it, and nothing installs by itself. Your files in `/media/internal` and your home folder are left as they are, and so are any backups OpenFrame Flash made on a stick used as a system.

The boot shows the firmware's bird, then Linux's own text, then the login prompt. When it's done the OpenFrame restarts, and `/var/lib/openframe-scripts/vanilla.log` keeps what happened. There's no going back other than writing the image to a stick again. To have plain Debian on an OpenFrame 1's internal memory, install the image there with OpenFrame Flash first, then run `of-settings vanilla` on the installed system.


## OpenFrame Flash: Installing onto an OpenFrame's Internal Memory

The image is also a flash stick, with OpenFrame Flash. Written to a USB stick (4 GB or more), it can install itself onto an OpenFrame 1's or OpenFrame 2's internal memory and bring the firmware up to date, without a network, and then go on to the next unit:

1. Write the image to the stick. In the `settings` folder of `OF-BOOT`, set `flash=yes` in `flash.txt`, and fill in any other settings for the unit (`wifi.txt`, `ethernet.txt`, `name.txt` and so on).
2. Put the stick in the OpenFrame and switch it on. The first time, the rest of the stick becomes a drive called `OF-BACKUP`. The screen says what's happening; don't switch off. The firmware and the internal memory are backed up to `OF-BACKUP` first, in a folder for the unit, and checked. If the firmware needs updating, that happens next and the OpenFrame restarts by itself. Then the new system is written to the internal memory and checked, and the stick's settings are copied onto it.
3. When it says it's done and switches off, remove the stick. The OpenFrame starts its new system, with the settings from step 1.
4. Back on the computer, the stick's settings are blank again (`flash.txt` still says yes), and `OF-BACKUP` has the unit's folder: `mmc.img.gz` (the internal memory as it was), `firmware.bin` and `info.txt`. Fill in the next unit's settings and repeat. A unit the stick has already done is left alone; set `flash=again` to install it again.

An OpenFrame 2's internal memory is twice an OpenFrame 1's (2 GB): the new system grows into the rest of it at its first start, and its backup takes twice the room and time. Its firmware goes to the OpenFrame 2 release, built on the Telio firmware, keeping the unit's own display driver.

With `backup=no` in `flash.txt`, only the firmware is backed up (a few seconds), not the internal memory, which saves a couple of minutes on a unit whose system is being thrown away anyway. The stick then doesn't make `OF-BACKUP`: its system fills the stick, so it can be used as a system too, and installs again whenever `flash.txt` says `flash=yes`.

Firmware the updater doesn't recognise is never touched, and the install stops before writing anything. Anything else that stops it says why on the screen and in the unit's `info.txt`. A power cut or restart part way through carries on from where it got to.

A stick that has been started as a system (without `flash=yes` the first time, or with `backup=no`) grows into the space `OF-BACKUP` would have had. It can still install while it carries the image copy: set `flash=yes`, and the units' folders, with their backups unless `backup=no`, go on the stick's own system in `/var/lib/openframe-flash/backups` (copy them off over SSH). A unit it has already done just starts the stick's system. `sudo of-flash flash` does the same by hand. `sudo of-flash backup` backs a unit up without installing anything; `sudo of-flash status` shows what the stick can do and what it has installed; `sudo of-flash clean` removes the copy of the image the stick carries (about 130 MB), which also happens by itself on a stick in use as a system that's running short of space.


## Configuration

### Settings on OF-BOOT

The `settings` folder in the `OF-BOOT` volume holds everything meant to be changed from any computer before (or after) the OpenFrame boots:

- `wifi.txt`: the name and password of the Wi-Fi network to join (leave the password empty for an open network), and optionally a fixed address.
- `ethernet.txt`: optionally a fixed address for the wired network.
- `accesspoint.txt`: sharing the wired network over Wi-Fi. With `share=yes`, a `name=` and a `password=` (8 to 63 printable characters), the OpenFrame becomes a Wi-Fi access point for the network its cable is on: phones and laptops that join are on that network itself, with addresses from its router, so everything on it can be found as usual. It's WPA2 with CCMP only, never an open network, and channel 1, 6 or 11 (the quietest, unless `channel=` names one). It only shares while the cable is in, only while `wifi.txt` names no network and there's no `network.yaml` (the card can do one or the other), and for now only on the OpenFrame 1 with its own Wi-Fi card. `of-netplan` puts `eth0` in a bridge, `br0`, which takes the wired network's address and MAC, and `of-accesspoint.service` runs hostapd on it (`/usr/lib/openframe/accesspoint`). Settings on the screen offers it beside Choose network while no network is set up.
- `backlight.txt`: settings for automatic brightness (`of-backlight auto`), such as night hours and when the screen turns off in the dark. Changes take effect within ten seconds.
- `network.yaml` (not there unless you add it): a full [netplan](https://netplan.io) configuration, for anything the `.txt` files can't do, such as several Wi-Fi networks. It's used as it is, and `wifi.txt` and `ethernet.txt` only fill in what it doesn't set up. If netplan can't use it, the network carries on without it and the login prompt says what's wrong.

In `wifi.txt` and `ethernet.txt`, leave `address`, `gateway` and `dns` empty for an address from the router (DHCP). For a fixed one, give the address with its prefix or mask (`192.168.1.50/24`, `192.168.1.50/255.255.255.0`, or just `192.168.1.50` for a /24) and the gateway (usually your router's address). DNS is the gateway unless you list servers, separated by commas; servers listed with an automatic address replace the router's. A setting that isn't right is ignored (the network stays automatic), and the login prompt says so, as does the interface, with an amber warning in its status bar. With both networks connected, the wired one carries the traffic.

With both Ethernet and Wi-Fi set up, the OpenFrame counts as online as soon as either has an address and a route out (`/usr/lib/openframe/online-any`, in place of systemd-networkd-wait-online), so what waits for the network at start-up, such as updates and music shares, never waits on the one that isn't connected.
- `interface.txt` (`sprite.txt` before November 2026): the interface's settings: `startup=` names an app to open whenever the OpenFrame starts, instead of the home screen (holding an app's tile and choosing "Open at startup" sets it too), and `calibration=` holds the touchscreen calibration from Settings on the screen.
- `services.txt`: the services added from the Shop, such as Lyrion Music Server or Shairport Sync. Each has a line saying whether it runs (`squeezelite=on` or `off`), and a line for each of its settings (`squeezelite.server=192.168.1.20`), as Settings, Services sets them. The interface adds a service's lines as it's installed and takes them away as it's removed.
- `test.txt`: `testing=yes` makes the OpenFrame a test unit, which takes OpenBeak's updates before they're released (see Test Units and Releases below). Leave it at `no` unless you're helping to test.
- `shares.txt`: network shares with music on them (`share=//server/folder`, with `username=` and `password=`, a block for each), for services such as Lyrion Music Server. They're also added and removed in Settings, under Services. `music-mount` mounts each read-only in a folder of its own under `/media/music`, at boot and every 5 minutes after for any that aren't, keeping the password out of the mount's options. USB drives go there too, read-only, as they're plugged in (FAT, exFAT, NTFS, ext2-4 and HFS+, but not a Mac's EFI partition or the OpenFrame's own), and come out of it when they're pulled out. Only a service whose manifest has `allow=music` can see `/media`.
- `ssh.txt`: logging in as `of`. `password=` sets its password (for SSH and `sudo`) at the next start, and is then emptied in the file, so the password never stays on `OF-BOOT`, which anyone can read; `key=` lines are public keys allowed to log in (the whole of a `.pub` file each), applied at every start. Images give `of` no password (every unit used to have the same one, `joggler`), so until one is set, here or in Settings on the screen, SSH needs a key; and until anyone can log in (a password or a key for a person's account, or a key for root), the SSH server doesn't start, so a new unit isn't listening with no way in. Setting a password in Settings on the screen starts it. `sudo` needs no password: `of` is the person's account, and nothing runs as it unless someone's logged in (the interface runs as a user of its own). On a flash stick the password stays in `ssh.txt`, so that each unit the stick installs gets it (and empties it in its own). Units set up before 22 November 2026 keep the password they had.
- `flash.txt`: `flash=yes` makes the stick install itself onto an OpenFrame's internal memory, and `backup=no` leaves out the internal memory's backup; see above. It's removed from the internal memory's system, and from a stick once it no longer carries the image copy.

A `network.yaml` copied into the root of `OF-BOOT` moves into `settings` at the next start. One with only the Wi-Fi name and password filled in becomes `wifi.txt`, and one with more in it becomes `settings/network.yaml`. The MAC address isn't written into it any more.

### Locale and Timezone

Images default to the `C.UTF-8` locale and UTC timezone. To configure for your local environment:

```
sudo dpkg-reconfigure locales
sudo dpkg-reconfigure tzdata
```

Running `dpkg-reconfigure locales` will present a menu to generate and select a locale (e.g. `en_GB.UTF-8` for the UK), while `dpkg-reconfigure tzdata` lets you select your timezone (e.g. Europe/London).

### Automatic Updates

OpenFrames running the interface keep themselves up to date: Debian's updates, and OpenBeak's (the interface, these scripts, the kernel and the firmware), installed by `of-update`, so owners never need to log in for them. It comes in `openframe-sprite-support`, so a unit made plain Debian (`of-settings vanilla`) has none of it.

- **When:** once a day at the owner's quiet time, within half an hour of it (`of-update-night.timer`): 03:00 unless they pick another hour in Settings on the screen or in `OF-BOOT/settings/updates.txt` (`time=11:00`), applied at each start by `of-update schedule`. Also ten minutes after a start if the last good update was over 20 hours ago (`of-update-catchup.timer`), for units that are off at that time or only on now and then. Neither happens with automatic updates turned off (Settings on the screen, or `automatic=no` in `updates.txt`), and then nothing is looked for until the owner taps Check now or Update now.
- **How:** the package lists, then every download, then the installing, in one run of dpkg (through python-apt, `of-update-apt`), checked afterwards for anything dpkg left unfinished. A power cut part way through can leave several packages half-done, which `of-dpkg-recover` finishes at the next start, and services whose packages changed are started again from the new version. Settings files changed on the unit are kept. The settings are in `/etc/apt/apt.conf.d/52openframe-updates`; apt's own daily timers are off.
- **Restarts:** a new kernel, or firmware to flash, takes effect at the next restart (`/run/reboot-required`, the Debian way). The quiet-time run restarts the unit straight afterwards when one's needed, whether for its own updates or one installed by hand earlier in the day, so a unit never restarts outside the owner's chosen hour by itself.
- **The interface** shows it all in Settings, under Updates: what's happening, with progress, what's waiting, and buttons to check, update or restart now. `sudo of-update status` says the same over SSH, and `sudo of-update run now` updates straight away.
- **What's new:** each of OpenBeak's repositories publishes notes for owners beside its packages (`news/<package>.news`), which `of-update` fetches when it looks for updates and the interface shows before anything's installed. They come from `News:` trailers in commit messages, a plain sentence each about what owners will notice (`News: The OpenFrame now updates itself overnight.`), turned into notes by version with `package/version.sh <overlay> --news` (and `crystalhd/version.sh --news` and `resampler/version.sh --news`, through `ci/news.sh`). Most commits need none.
- To stop it: `sudo systemctl disable --now of-update-night.timer of-update-catchup.timer` (enabled once per system, so that sticks).

### Erasing an OpenFrame

Settings, About, has **Erase everything** (asked twice), for passing a unit on; over SSH it's `sudo of-reset --yes`, and `sudo of-reset --dry-run` says what it would do. It puts the unit back as its image left it: the packages the image didn't have go (the image records its own, `/usr/lib/openframe/image-packages`, and anything one of those needs now stays), the settings on OF-BOOT go back to the templates, every way in goes (of's password, keys and files, root's keys, other accounts, the SSH host keys), with of-netplan's copies of the old settings, the interface's home screen, apps' data and the hostname, and a new machine-id is made. The firmware, the kernel and every update, the unit's MAC and the touch calibration stay. Then it restarts. Images from before 23 November 2026 have no package list, so their packages are left as they are.

### Test Units and Releases

Everything OpenBeak publishes goes to a **testing** suite first (`trixie-testing`, in each of linux., kernel. and firmware.openbeak.net). Only test units take it: an OpenFrame becomes one when `OF-BOOT/settings/test.txt` says `testing=yes`, from its next start (`test-settings`). Put that file on a flash stick and every unit it installs is a test unit. `testing=no` takes it out again, keeping what it has until the releases catch up. Settings, About, says when a unit is one.

Each repository keeps an issue, *Waiting in testing*, the same in each, assigned to Andy, so GitHub sends a note when something new is in testing. It lists each package waiting with its `News:` notes since the released version straight under it, so whoever's testing knows what to look at (first, as GitHub's notification shows the start of the issue, and no table), then a table of the versions in testing and released, and what to check every time if the repository keeps a list (`testing-checks.md` beside its `testing-issue.sh`: the kernel's). Replying **ok** (just the word) releases it to every OpenFrame (`promote.yml`), and they install it the next night. **no** keeps it back. Each issue holds one decision: anything published after the reply goes in a new issue, and the promotion closes the one answered. An ok releases only what its issue lists, and an issue's list never grows: something new reaching testing before the reply gets a new issue in its place, and the old one is closed, so nothing goes out that wasn't there to be tested. A reply on a closed issue does nothing. A kernel's image is built with it while it's in testing and published as the latest image when the kernel is promoted. A push build's image installs everything from testing. `ci/apt-suite.sh` does the repositories' part (`tests/test_apt_suite.sh`).

Promotion order looks after itself. A package that needs a newer version of another says so (the interface's `Depends: openframe-scripts (>= ...)`), so units hold it back until both are released. And before promoting, `promote.yml` checks that everything the released suite would then hold installs on an OpenFrame that isn't a test unit (`ci/promote-check.sh`, in an i386 Trixie container). If it wouldn't, nothing is promoted, and the issue says why.


## Overlays

The overlay files modify the vanilla system to provide some necessary and some nice-to-have features, including automatically configured GRUB, network settings from the `/boot` volume (ideal for preconfiguring), sensible system defaults, and minimal firmware files.

Two packages are built from the overlay at the same version (`package/build.sh`). `openframe-scripts` is the OpenFrame as hardware: booting, power cuts, the screen, sound, the network and the settings folder, which every OpenFrame has. `openframe-sprite-support` holds what only the interface and its apps use: `of-update`, the media and music folders, OpenFrame Flash, `of-reset`, the boot splash and the apps repository's key and pin. The interface depends on it, and `of-settings vanilla` removes the two together. Anything new goes in `openframe-scripts` unless it's listed in `SUPPORT` at the top of `package/build.sh`.

Firmware in `/usr/lib/firmware/updates` is part of the `openframe-scripts` package, so existing systems get changes to it too. It holds `stac9202.patch`, which sets up the audio codec's headphone and speaker pins on both the OpenFrame 1 and 2. It also holds files that the kernel's built-in drivers list but Debian doesn't ship yet, such as `rtl_nic/rtl8127a-1.fw` for r8169. The OpenFrame doesn't use those, but without them every initramfs rebuild warns "Possible missing firmware".

The firmware's EFI shell starts the kernel directly through its EFI stub rather than through GRUB, which loads the kernel and initrd about five times faster and saves around ten seconds per boot. Because the shell only starts `.efi` files and the boot volume has no room for a second copy, the kernel is kept as `/boot/vmlinuz.efi`; the kernel hooks and `of-bootnsh` look after this. An empty `vmlinuz-<version>` stays in its place so that `update-initramfs` can still find the kernel. After each kernel upgrade, older kernels and `System.map` are removed from `/boot`, so there's always room to rebuild the initrd and install the next kernel. Run `sudo of-settings efistub disable` to boot through GRUB instead.

GRUB is otherwise only a safety net for the internal memory. The stock firmware freezes loading a file the size of the kernel from there, which BirdsLikeWires firmware 26.11.22 and later fixes, and `BlwMmcFix.efi` fixes for the stock firmware until the next reset. A system on the internal memory runs `BlwMmcFix.efi` before the kernel on any firmware: it succeeds whether it fixed the driver or found it fixed already, so the kernel starts directly whatever is on the firmware chip, even after it was changed by other means. Only if it doesn't recognise the driver does the system boot through GRUB, which reads the kernel in small pieces. It's GRUB 2.12, built from Debian's `grub-efi-ia32-bin` by `of-grubbuild.sh`, and quiet: nothing shows on the screen. Images start the kernel directly from their first boot, and those built for the internal memory have GRUB after `BlwMmcFix.efi`.

`startup.nsh` and `boot.nsh` both first switch the shell to their own volume, which they find by a marker file named after the boot partition (`ofboot-<partition UUID>`); `startup.nsh` then runs its own volume's `boot.nsh`. Without that, a file named without a volume is looked for on whichever volume the shell lists first, which can be the internal memory: a stick's `boot.nsh` would start the internal memory's kernel or GRUB if it had one. With BirdsLikeWires firmware 26.11.30 or later, a USB stick with `startup.nsh` is listed first, so a stick with a system on it always starts itself.

With BirdsLikeWires firmware the unit's MAC address lives in the unit, not on the stick: the firmware keeps it in NVRAM and gives the wired network chip a LAN MAC made from it before any OS starts, along with a UUID and, for a WLAN card, a serial number. With a card it's the card's own MAC (the LAN MAC is `02` then the card's last five octets); with no card it's a MAC generated once for that unit, which every stick in it then uses. If the card is taken out the unit generates a new one rather than keep the card's, which may be in another unit by now, and if the card comes back the unit uses it again. Linux can't write NVRAM, so when it needs a MAC stored, `of-bootnsh` puts `BlwMac.efi` into `boot.nsh` and reboots; `BlwMac.efi` stores the MAC and resets the unit straight away, and the next boot carries on as normal. That happens only when the MAC changes, such as the first boot of a stick in a unit or a card swap, and costs about a minute; an ordinary boot writes nothing.

On its first boot each system also gives its disk identifiers (partition-table ID, labels and filesystem UUIDs) random values, and names its partitions by partition UUID from then on. A stick and the internal memory written from the same image then never mistake each other's partitions for their own.

OpenFrames often lose power without warning, so the system is built to shrug that off. The root filesystem is ext4, whose journal replays in a moment after a power cut (systems on earlier ext2 images gain a journal the first time `openframe-scripts` updates), and the kernel lets the boot-time check repair anything else without asking. `/boot` is FAT, which has no journal, so it's mounted read-only and checked at boot: package installs and the OpenFrame scripts make it writable only while they write to it, and it's mounted `dirsync`, so a cut mid-write leaves the old file or the new one. If a cut interrupts a package installation, `of-dpkg-recover` finishes it or reinstalls the package at the next boot, downloading it once the network is up if it has to. To change something on `/boot` by hand, make it writable first with `sudo of-settings bootrw enable`; `sudo of-settings bootrw disable`, or the next boot, puts it back. The internal memory is never erased while the system runs from it. Its MMC is too old to have TRIM, so a discard becomes erases of whole 512 KiB groups, which an old card gains nothing from. A udev rule sets the card's `discard_max_bytes` to 0 when the root is on it, so `fstrim`, `mkfs` and anything else are told it can't, and Debian's weekly `fstrim` is skipped while anything from the MMC is mounted. OpenFrame Flash, which runs from a USB stick, still erases the card before it writes a new system. The system also keeps its writes to the card down. The root is mounted with `lazytime`, and the time is saved every quarter of an hour rather than every minute. The media folder's quota is only looked at again when the free space has changed, and its check reads the superblock rather than running `tune2fs`, which writes a test file to `/` each time. The initrd is put together in `/tmp` rather than `/var/tmp`, which saves about 25 MiB of writes at every rebuild.

The internal memory can also lose data by itself. An OpenFrame 1's 2009 MMC, moving blocks about to spread its wear, was found to have lost two libraries, which read back as zeros, and overwritten some of the filesystem's own records with what it had moved. Neither the card nor the kernel reported an error, and the kernel kept using its good copies in memory until the next start. So the root filesystem is checked in full at every start, before it's made writable (its maximum mount count is 1, which openframe-scripts sets on older systems), and the check repairs damaged records by itself. An error the kernel finds makes the root read-only straight away. That takes about two seconds on an OpenFrame 1. And the night's update ends by checking the system straight from the card (`/usr/lib/openframe/verify`, about 40 s at idle priority), after the update, whose writing is the likeliest to set the card off. It compares every package's files with their checksums, apart from settings files, and the root's superblock, group descriptors, bitmaps and inodes with their own. It also checks that each package's own records are there, and everything they list in the system's folders, links included, and a file the card can't read counts as damaged. A package with a damaged file is installed again at its version, at most ten a night, and never again at a version that was still damaged straight after. Damaged records can't be put right while the system runs from them, so the night's restart then happens anyway, before anything is installed, and the start-up check repairs them. If the same damage is still reported after a full check, there's no restart for it again. If the check can't run at all, Python is the likely casualty, so its packages are installed again and the check tried once more. What it found is in `/var/lib/openframe-verify/status`. With automatic updates off, the check still runs and says what it found, but nothing is installed or restarted. If the files the system needs to start are damaged badly enough that it can't, the answer is to install it again.

It should be possible to use updated microcode for the Intel Atom Z520, if that's of concern to you. The microcode you need is `06-1c-02` from [Intel's repository](https://github.com/intel/Intel-Linux-Processor-Microcode-Data-Files/tree/main/intel-ucode). If you have any luck, let me know.


## Crystal HD

Sound at another rate than the OpenFrame's mixer (48 kHz into its 44.1 kHz, say) is resampled by `openframe-resampler`, the Speex resampler built for the OpenFrame's Atom, rather than ALSA's linear converter, which leaves false tones in the treble; see [resampler/README.md](resampler/README.md).

An OpenFrame 2 with a Broadcom Crystal HD decoder card in its mini PCIe slot can play H.264 video up to 1080p with `chdplay`, from the optional `openframe-crystalhd` package (`sudo apt install openframe-crystalhd`). The package holds the Crystal HD library with our fixes, the card's firmware and the player. The kernel driver comes with the OpenFrame kernel and loads by itself when the card is fitted; see [crystalhd/README.md](crystalhd/README.md).

## Spotify Soloist

The optional `openframe-spotify-soloist` system add-on acquires the official
ARM32 Soloist executable from Spotify and runs it through `qemu-arm` with an
isolated ARMhf libpulse-to-ALSA shim. Audio goes directly through OpenFrame's
existing `/etc/asound.conf` default, with no PulseAudio/PipeWire daemon,
Lyrion plugin, ffmpeg or relay. Setup, the protected API key, automatic first
start, expiry updates and troubleshooting are in
[spotify-soloist/README.md](spotify-soloist/README.md).

## Scripts

Some of these are more useful than others, depending upon your build environment. You'll definitely want `of-imgcreate.sh`, while the others are mostly for self-hosted setups or building an image manually.

### of-builder.sh

So you want to automatically build images for OpenFrame devices on your server? This is the script for you.

The OpenFrame devices are all 32-bit, so you're going to need a i386 environment. Our solution is to create a 32-bit chroot on a 64-bit system. For Debian Trixie it can be achieved like this:

```
sudo apt install debootstrap schroot
sudo nano /etc/schroot/chroot.d/i386.conf
```

Copy in:

```
[i386]
description=i386
type=directory
union-type=overlay
directory=/var/lib/schroot/chroots/i386
personality=linux32
groups=root,sudo
root-groups=root,sudo
```

Then install the base system with debootstrap:

```
sudo mkdir -p /var/lib/schroot/chroots/i386
sudo debootstrap --arch=i386 trixie /var/lib/schroot/chroots/i386 http://deb.debian.org/debian
```

Hop in to the chrooted environment like this:

```
sudo schroot -c source:i386
```

You can then complete the setup of your build environment.

```
rm /var/lib/dpkg/statoverride 
rm /var/lib/dpkg/lock
dpkg --configure -a
apt update && apt upgrade
apt install autoconf bc bison build-essential curl debhelper debootstrap dosfstools flex git libelf-dev libncurses5-dev libssl-dev lsb-release parted rsync wget 
```

The build server runs a command like this from its crontab:

```
1 1 * * * schroot -c i386 -u root -- bash -c "cd /home/debian/build ; /home/debian/openframe-linux/of-builder.sh 'debian' 'bookworm' 'http://deb.debian.org/debian' '6.1' '/home/debian/www' &> /home/debian/www/logs/bookworm-6.1_`date +'\%Y-\%m-\%d-\%H\%M'`.txt"
```


### of-cnc.sh

This script provides a handy method of copying everything back from a storage device for packaging up into a .tgz. That .tgz can then magically be used by __ofimgcreate.sh__ to generate a reasonably fresh image.


### of-imgcreate.sh

This script does the hard work of creating an image file of a given size, creating  filesystem on it, mounting it, and then going on to fetch and install Ubuntu using debootstrap.

You will also need the overlay files provided in this repo and some working kernel image packages.


### of-imgmnt.sh

Used to mount image files for minor tweaks, meaning we don't need to rebuild things every time. Now with variable partition support!


### of-serverclean.sh

Basic build server cleaning script. Give it directories to clean line-by-line in a text file and once server drive space drops below 5 GB it removes any directories (and obviously their contents) that are older than 12 months.

## Licence

This repository is under the GNU General Public License, version 3 or (at your option) any later
version (see [LICENSE](LICENSE)). Copyright 2014-2026 Andrew Davison. It was under the MIT licence
until November 2026, and copies from before then can still be used under those terms. The files
below come from elsewhere and keep their own terms.

- `overlay-*/usr/lib/firmware/updates/brcm/` and `overlay-*/usr/lib/firmware/updates/rtl_nic/`:
  firmware from linux-firmware, each folder with its licence file.
- `overlay-*/usr/lib/firmware/rt2870.bin`: Ralink's firmware for the RT2870, RT3070 and RT5370 USB
  Wi-Fi chips (the `rt2800usb` driver), from linux-firmware, with its licence alongside.
- `overlay-*/usr/lib/openframe/grubq.efi`: GRUB, under the GPL version 3 or later. `of-grubbuild.sh`
  builds it from Debian's `grub-efi-ia32-bin`, whose source Debian publishes.
- The `openframe-crystalhd` package's library and firmware, which `crystalhd/build.sh` fetches rather
  than this repository holding: see `crystalhd/copyright`.
- The `openframe-resampler` package's resampler, speexdsp's `resample.c` (BSD-3-Clause), which
  `resampler/build.sh` takes from Debian's source package, and `resampler/rate_openframe.c`, from
  alsa-plugins (BSD-3-Clause): see `resampler/copyright`.
