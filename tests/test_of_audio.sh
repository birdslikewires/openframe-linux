#!/bin/bash
# test_of_audio.sh: of-audio (overlay-debian-trixie/usr/local/sbin/of-audio), where the sound
# goes, with stand-ins for /proc/asound and amixer: the OpenFrame's own card mixed through
# dmix; the images' old asound.conf taken over, someone's own left alone (hotplug too); a
# DAC new to the unit becoming the output at a low volume, the OpenFrame's own while it's
# unplugged, and back to it once it's in again; direct (plug straight to the DAC, its volume
# at full) and back (low again); the OpenFrame's own chosen with the DAC in, and kept; a DAC
# with no volume control getting a software one; a unit whose only card is a DAC; status;
# Playback in front of the mixer, made at once and at full, and the alert device for alarms
# on the OpenFrame's own card (with a DAC too), and what status says an alarm mutes;
# the OpenFrame 2's DECT base (USB, mono at 16 kHz) not taken for a DAC; an M2Tech hiFace DAC
# (its own driver, no stream0) taken for one; set refusing what
# it doesn't know. In a Debian Trixie container (Docker) unless it's root
# in one:
#   bash tests/test_of_audio.sh
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
if [ "$(id -u)" -ne 0 ] || [ ! -e /.dockerenv ]; then
	exec docker run --rm -v "$HERE:/src:ro" debian:trixie bash /src/tests/test_of_audio.sh
fi
FAILS=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; [ -n "${2:-}" ] && sed 's/^/       /' <<< "$2" | tail -14; FAILS=$((FAILS + 1)); }

A=/src/overlay-debian-trixie/usr/local/sbin/of-audio
export OF_AUDIO_PROC=/tmp/proc OF_AUDIO_SYS=/tmp/sys OF_AUDIO_ASOUND=/tmp/asound.conf OF_AUDIO_ALERT=/tmp/conf.d/60-openframe-alert.conf OF_AUDIO_ALARM_NEXT=/tmp/alarm-next OF_AUDIO_STATE=/tmp/state OF_AUDIO_NOBOOTRW=1 OF_AUDIO_SETTLE=0
AL=/tmp/conf.d/60-openframe-alert.conf
mkdir -p /boot/settings /usr/lib/openframe/settings /tmp/proc /tmp/mix /stub
cp /src/overlay-debian-trixie/boot/settings/audio.txt /usr/lib/openframe/settings/
cp /src/overlay-debian-trixie/boot/settings/audio.txt /boot/settings/
T=/boot/settings/audio.txt

# amixer: each card's controls are files in /tmp/mix/<card>/ holding their level ("none" for
# a switch with no volume)
cat > /stub/alsactl <<'EOF'
#!/bin/bash
echo "alsactl $*" >> /tmp/alsactl.calls
EOF
chmod 755 /stub/alsactl
cat > /stub/amixer <<'EOF'
#!/bin/bash
[ "$1" = -q ] && shift
[ "$1" = -M ] && shift
card=$2 cmd=$3 name=${4:-}
d=/tmp/mix/$card
case "$cmd" in
	scontrols) for f in "$d"/*; do [ -e "$f" ] && echo "Simple mixer control '${f##*/}',0"; done ;;
	sget) [ -e "$d/$name" ] || exit 1; echo "Simple mixer control '$name',0"
	      # (a software one, softvol's, is a volume alone, as ALSA has it)
	      if [ "$(cat "$d/$name")" = none ]; then echo "  Capabilities: pswitch"
	      elif [ "$name" = OpenFrame ] || [ "$name" = Playback ]; then echo "  Capabilities: volume"
	      else echo "  Capabilities: pvolume pswitch"; fi ;;
	sset) [ -e "$d/$name" ] && echo "${5%\%}" > "$d/$name" ;;
esac
EOF
chmod 755 /stub/amixer
# aplay: playing through the default makes its software controls (at full, as ALSA does)
cat > /stub/aplay <<'EOF'
#!/bin/bash
cat > /dev/null
awk '/type softvol/ { s = 1 } s && /name "/ { split($0, q, "\""); n = q[2] } s && /card "/ { split($0, q, "\""); print q[2], n; s = 0 }' /tmp/asound.conf |
	while read -r card name; do [ -e "/tmp/mix/$card/$name" ] || echo 100 > "/tmp/mix/$card/$name"; done
exit 0
EOF
chmod 755 /stub/aplay
# systemctl: what's restarted
printf '#!/bin/sh\necho "systemctl $*" >> /tmp/restarts\n' > /stub/systemctl; chmod 755 /stub/systemctl
# processes playing: a service, a Sprite app, Sprite, and one in a login
export OF_AUDIO_PROCFS=/tmp/procfs
player() {    # player <pid> <cgroup>
	mkdir -p /tmp/procfs/$1/fd; ln -sf /dev/snd/pcmC0D0p /tmp/procfs/$1/fd/5; ln -sf /dev/null /tmp/procfs/$1/fd/0
	echo "0::$2" > /tmp/procfs/$1/cgroup
}
export PATH="/stub:$PATH"

builtin() { printf ' 0 [MID            ]: HDA-Intel - HDA Intel MID\n                      HDA Intel MID at 0xd01c0000 irq 16\n'; }
dac() { printf ' %s [DAC            ]: USB-Audio - USB Audio DAC\n                      Burr-Brown from TI USB Audio DAC at usb-0000:00:1d.1-2, full speed\n' "$1"; }
# sysfs: each card's device, the OpenFrame's own on PCI (no USB ids), a USB card's its USB
# interface, with the ids on the device above it
sysusb() {    # sysusb <card> <port> <vid> <pid>
	mkdir -p /tmp/sysdev/usb1/$2/$2:1.0 /tmp/sys/card$1; echo $3 > /tmp/sysdev/usb1/$2/idVendor; echo $4 > /tmp/sysdev/usb1/$2/idProduct
	ln -sfn /tmp/sysdev/usb1/$2/$2:1.0 /tmp/sys/card$1/device
}
cards() { : > /tmp/proc/cards; rm -rf /tmp/proc/card*/ /tmp/sys /tmp/sysdev; for c in "$@"; do case $c in
	mid) builtin >> /tmp/proc/cards; mkdir -p /tmp/proc/card0 /tmp/sysdev/pci0000:00/0000:00:1b.0 /tmp/sys/card0; echo 0x8086 > /tmp/sysdev/pci0000:00/0000:00:1b.0/vendor
	     ln -sfn /tmp/sysdev/pci0000:00/0000:00:1b.0 /tmp/sys/card0/device ;;
	dac*) n=${c#dac}; dac "$n" >> /tmp/proc/cards; mkdir -p /tmp/proc/card$n; echo 08bb:2704 > /tmp/proc/card$n/usbid
	      printf 'Burr-Brown from TI USB Audio DAC at usb-0000:00:1d.1-2, full speed : USB Audio\n\nPlayback:\n  Status: Stop\n  Interface 1\n    Altset 1\n    Format: S16_LE\n    Channels: 2\n    Endpoint: 0x02 (2 OUT) (ADAPTIVE)\n    Rates: 32000, 44100, 48000\n' > /tmp/proc/card$n/stream0 ;;
	other*) n=${c#other}; printf ' %s [Audio          ]: USB-Audio - USB Audio Device\n                      C-Media Electronics Inc. USB Audio Device at usb-0000:00:1d.1-3, full speed\n' "$n" >> /tmp/proc/cards
	      mkdir -p /tmp/proc/card$n; echo 0d8c:0014 > /tmp/proc/card$n/usbid
	      printf 'C-Media USB Audio Device : USB Audio\n\nPlayback:\n  Interface 1\n    Altset 1\n    Format: S16_LE\n    Channels: 2\n    Rates: 44100, 48000\n' > /tmp/proc/card$n/stream0 ;;
	vega*) n=${c#vega}; printf ' %s [USB            ]: USB-Audio - VegaOne USB\n                      Philips VegaOne USB at usb-0000:00:1d.1-1, full speed\n' "$n" >> /tmp/proc/cards
	      mkdir -p /tmp/proc/card$n; echo 04cc:5556 > /tmp/proc/card$n/usbid
	      printf 'Philips VegaOne USB : USB Audio\n\nPlayback:\n  Interface 1\n    Altset 1\n    Format: S16_LE\n    Channels: 1\n    Rates: 16000\n\nCapture:\n  Interface 2\n    Channels: 1\n    Rates: 16000\n' > /tmp/proc/card$n/stream0 ;;
	# an M2Tech hiFace DAC (North Star's), with a driver of its own: no usbid or stream0, its ids in sysfs alone
	star*) n=${c#star}; printf ' %s [Star           ]: snd-usb-hiface - North Star\n                      North Star at usb-0000:00:1d.7-1\n' "$n" >> /tmp/proc/cards
	      mkdir -p /tmp/proc/card$n/pcm0p /tmp/mix/Star; sysusb $n 1-1 04b4 931b ;;
	# a USB card with a driver of its own whose formats aren't known (a Native Instruments interface)
	caiaq*) n=${c#caiaq}; printf ' %s [A4DJ           ]: snd-usb-caiaq - Audio 4 DJ\n                      Native Instruments Audio 4 DJ (usb-0000:00:1d.7-2)\n' "$n" >> /tmp/proc/cards
	      mkdir -p /tmp/proc/card$n; sysusb $n 1-2 17cc 0839 ;;
	esac; done; }
mkdir -p /tmp/mix/MID /tmp/mix/DAC
echo 50 > /tmp/mix/MID/Master; echo none > /tmp/mix/MID/IEC958
echo 90 > /tmp/mix/DAC/PCM
pcm() { grep -o 'hw:CARD=[A-Za-z0-9_]*' /tmp/asound.conf | head -1; }
# asound.conf: the output's part (an alarm's devices are in a file of their own, $AL)
conf() { cat /tmp/asound.conf; }
setting() { sed -n "s/^$1=//p" $T; }

# The images' old asound.conf, taken over.
cat > /tmp/asound.conf <<'EOF'
pcm.mixer {
  type dmix
  ipc_key 3141
  ipc_key_add_uid false
  ipc_perm 0666
  slave {
    channels 2
    pcm {
      type hw
      card 0
    }
  }
  bindings {
    0 0
    1 1
  }
}

pcm.!default {
  type plug
  slave.pcm "mixer"
}

ctl.!default {
  type hw
  card 0
}
EOF
cards mid
out=$(bash $A apply 2>&1)
[ "$(pcm)" = hw:CARD=MID ] && grep -q 'type dmix' /tmp/asound.conf && grep -q '^ctl.!default' /tmp/asound.conf && head -1 /tmp/asound.conf | grep -q '^# Written by of-audio' &&
	ok "the OpenFrame's own, mixed; the old asound.conf taken over" || bad "the OpenFrame's own, mixed" "$out
$(cat /tmp/asound.conf)"
st=$(bash $A status)
grep -qx 'card=MID builtin - HDA Intel MID' <<< "$st" && grep -qx output=MID <<< "$st" && grep -qx mixer=Master <<< "$st" && grep -qx direct=no <<< "$st" &&
	ok "status: the card, the output, its volume control" || bad "status" "$st"
# Playback in front of the mixer, made at once at full; the alert device in the mixer, past it
block() { cat /tmp/asound.conf $AL 2>/dev/null | sed -n "/^pcm\.$1 {/,/^}/p"; }
block playback | grep -q 'slave.pcm "mixer"' && block playback | grep -q 'card "MID"' && block '!default' | grep -q 'slave.pcm "playback"' &&
	block alert | grep -q 'slave.pcm "mixer"' && [ -z "$(block alert_mixer)" ] && [ "$(cat /tmp/mix/MID/Playback 2>/dev/null)" = 100 ] &&
	! grep -q alert /tmp/asound.conf && head -1 $AL | grep -q '^# Written by of-audio' &&
	ok "Playback in front of the mixer, at full; an alarm's sound past it, in a file of its own" || bad "Playback and alert" "$(cat /tmp/asound.conf $AL; ls /tmp/mix/MID)"
grep -qx alert=yes <<< "$st" && grep -qx mute=Playback <<< "$st" && ok "status: an alarm mutes Playback" || bad "status: alert and mute" "$st"
echo 0 > /tmp/mix/MID/Playback
bash $A apply 2>/dev/null
[ "$(cat /tmp/mix/MID/Playback)" = 100 ] && ok "Playback left down (Sprite stopped as an alarm rang): at full again" || bad "Playback put back" "$(cat /tmp/mix/MID/Playback)"

# Someone's own asound.conf: left alone, by hotplug too.
printf 'pcm.!default { type hw card 1 }\n' > /tmp/asound.conf
cards mid dac1
out=$(bash $A hotplug 2>&1)
[ "$(cat /tmp/asound.conf)" = 'pcm.!default { type hw card 1 }' ] && [ "$(setting output)" = builtin ] && [ "$(cat /tmp/mix/DAC/PCM)" = 90 ] && [ ! -e $AL ] &&
	bash $A status | grep -qx managed=no && ok "someone's own asound.conf: left alone, DAC and all" || bad "someone's own asound.conf" "$out"
rm /tmp/asound.conf

# A DAC new to the unit: the output, low.
cards mid
bash $A hotplug 2>/dev/null
cards mid dac1
out=$(bash $A hotplug 2>&1)
[ "$(setting output)" = 08bb:2704 ] && [ -z "$(setting direct)" ] && [ "$(pcm)" = hw:CARD=DAC ] && grep -qx $'\tipc_key 314208820' /tmp/asound.conf &&
	[ "$(cat /tmp/mix/DAC/PCM)" = 25 ] && ok "a new DAC: the output, mixed, at 25%" || bad "a new DAC" "$out
$(cat $T | grep -v '^#')
$(cat /tmp/asound.conf)"
echo 60 > /tmp/mix/DAC/PCM

# A DAC, mixed: Playback on the DAC, an alarm's sound on the OpenFrame's own card in a mixer of its own (never the DAC)
block playback | grep -q 'card "DAC"' && block alert | grep -q 'slave.pcm "alert_mixer"' && block alert_mixer | grep -q 'pcm "hw:CARD=MID"' &&
	block alert_mixer | grep -qx $'\tipc_key 314108820' && ! block alert_mixer | grep -q DAC && bash $A status | grep -qx mute=Playback &&
	ok "a DAC, mixed: Playback on it, an alarm's sound on the OpenFrame's own card" || bad "a DAC's alert device" "$(cat /tmp/asound.conf $AL)"

# Alarms through the DAC too (alarms=yes): alert_dac into its mixer, past Playback; set for that DAC alone; a service playing isn't restarted for it, as nothing else changes
rm -rf /tmp/procfs /tmp/restarts; player 101 /system.slice/shairport-sync.service
before=$(cksum < /tmp/asound.conf)
bash $A set alarms=yes 2>/dev/null
block alert_dac | grep -q 'slave.pcm "mixer"' && [ "$(setting alarms)" = 08bb:2704 ] && bash $A status | grep -qx alarms=yes &&
	bash $A status | grep -qx mute=Playback && block alert | grep -q 'slave.pcm "alert_mixer"' && [ ! -e /tmp/restarts ] && [ "$(cksum < /tmp/asound.conf)" = "$before" ] &&
	ok "alarms through the DAC: alert_dac into its mixer, the OpenFrame's own still rung, asound.conf untouched, nothing restarted" || bad "alarms through the DAC" "$(setting alarms); $(cat /tmp/restarts 2>&1); $(cat /tmp/asound.conf $AL)"
bash $A set direct=yes 2>/dev/null
block alert_dac | grep -q 'slave.pcm "hw:CARD=DAC"' && bash $A status | grep -qx mute= &&
	ok "and direct: alert_dac to the DAC itself, nothing to mute by (what plays stops)" || bad "alarms through a direct DAC" "$(bash $A status; cat $AL)"
bash $A set direct=no 2>/dev/null
before=$(cksum < /tmp/asound.conf)
bash $A set alarms=no 2>/dev/null
[ -z "$(block alert_dac)" ] && [ -n "$(block alert)" ] && [ -z "$(setting alarms)" ] && bash $A status | grep -qx alarms=no && [ "$(cksum < /tmp/asound.conf)" = "$before" ] &&
	ok "alarms=no: the OpenFrame's own alone again" || bad "alarms=no" "$(setting alarms); $(cat $AL)"
# An apply while an alarm rings (a DAC plugged in, say): Playback left as Sprite has it, down
echo "ringing=$(( $(date +%s) + 600 ))" > /tmp/alarm-next
echo 0 > /tmp/mix/DAC/Playback
bash $A apply 2>/dev/null
[ "$(cat /tmp/mix/DAC/Playback)" = 0 ] && ok "while an alarm rings: Playback left down" || bad "Playback while an alarm rings" "$(cat /tmp/mix/DAC/Playback)"
echo "ringing=0" > /tmp/alarm-next
bash $A apply 2>/dev/null
[ "$(cat /tmp/mix/DAC/Playback)" = 100 ] && ok "and after: at full again" || bad "Playback after an alarm" "$(cat /tmp/mix/DAC/Playback)"
rm -rf /tmp/procfs /tmp/restarts
echo 60 > /tmp/mix/DAC/PCM

# Unplugged: the OpenFrame's own; back in: the DAC again, its volume as it was.
cards mid
bash $A hotplug 2>/dev/null
[ "$(pcm)" = hw:CARD=MID ] && [ "$(setting output)" = 08bb:2704 ] && ok "unplugged: the OpenFrame's own, the DAC still chosen" || bad "unplugged" "$(cat /tmp/asound.conf)"
cards mid dac1
bash $A hotplug 2>/dev/null; rc=$?
[ "$(pcm)" = hw:CARD=DAC ] && [ "$(cat /tmp/mix/DAC/PCM)" = 60 ] && ok "back in: the DAC, its volume as it was" || bad "back in" "$(cat /tmp/mix/DAC/PCM)"
# Nothing new (as at most starts): still a success, or systemd shows the service as failed
[ $rc -eq 0 ] && ok "hotplug with no new DAC: exit 0" || bad "hotplug with no new DAC: exit $rc"

# openframe-resampler's converter: plug uses it where it's installed (not the linear one),
# and the mixer's periods are 4410 frames at 44.1 kHz (147 x 30: 48 kHz meets it at 160/147).
grep -q 'period_size 4410' /tmp/asound.conf && grep -q 'buffer_size 17640' /tmp/asound.conf && ! grep -q rate_converter /tmp/asound.conf &&
	ok "the mixer's periods 4410 frames; no converter named without openframe-resampler" || bad "periods, no converter" "$(cat /tmp/asound.conf)"
touch /tmp/rate_openframe.so
OF_AUDIO_RATEMOD=/tmp/rate_openframe.so bash $A apply 2>/dev/null
[ "$(conf | grep -cF 'rate_converter [ "openframe" "linear" ]')" = 1 ] && block alert | grep -qF 'rate_converter [ "openframe" "linear" ]' && ok "with openframe-resampler: plug uses its converter, an alarm's too" || bad "the converter" "$(cat /tmp/asound.conf)"
OF_AUDIO_RATEMOD=/tmp/rate_openframe.so bash $A set direct=yes 2>/dev/null
grep -qF 'rate_converter [ "openframe" "linear" ]' /tmp/asound.conf && grep -q 'slave.pcm "hw:CARD=DAC"' /tmp/asound.conf && ! conf | grep -q period_size &&
	ok "direct: the converter too (for a rate the DAC can't take), no mixer periods" || bad "direct, the converter" "$(cat /tmp/asound.conf)"
OF_AUDIO_RATEMOD=/tmp/rate_openframe.so bash $A set direct=no 2>/dev/null
rm /tmp/rate_openframe.so
bash $A apply 2>/dev/null
echo 60 > /tmp/mix/DAC/PCM

# Mixed, the DAC runs in its fullest format at 44.1 kHz when it takes it (so 44.1 kHz music
# isn't resampled, and a change of mode is less often a change of what it's sent).
grep -q 'rate 44100' /tmp/asound.conf && grep -q 'format S16_LE' /tmp/asound.conf &&
	ok "mixed: the DAC at 44.1 kHz in its fullest format" || bad "mixed: the DAC's rate and format" "$(cat /tmp/asound.conf)"

# Direct: straight to it, its volume at full; and back, low.
out=$(bash $A set direct=yes 2>&1)
grep -q 'slave.pcm "hw:CARD=DAC"' /tmp/asound.conf && ! conf | grep -q 'format ' && ! conf | grep -q 'rate ' &&
	! conf | grep -q dmix && ! conf | grep -q softvol && [ "$(cat /tmp/mix/DAC/PCM)" = 100 ] &&
	bash $A status | grep -qx mixer= && bash $A status | grep -qx direct=yes && ok "direct: plug straight to the DAC, its volume at full" || bad "direct" "$out
$(cat /tmp/asound.conf)"
block alert_mixer | grep -q 'pcm "hw:CARD=MID"' && bash $A status | grep -qx mute=PCM && bash $A status | grep -qx alert=yes &&
	ok "direct: an alarm's sound on the OpenFrame's own card, the DAC muted by its own control" || bad "direct: alert and mute" "$(bash $A status; cat /tmp/asound.conf)"
bash $A set direct=no 2>/dev/null
conf | grep -q dmix && [ "$(cat /tmp/mix/DAC/PCM)" = 25 ] && ok "volume control again: mixed, low" || bad "volume control again" "$(cat /tmp/mix/DAC/PCM)"

# Direct, and the DAC's level put back by ALSA as it comes in again (a replug, a power cut):
# the next hotplug has it at full again, with no slider there to raise it.
bash $A set direct=yes 2>/dev/null
echo 30 > /tmp/mix/DAC/PCM
bash $A hotplug 2>/dev/null
[ "$(cat /tmp/mix/DAC/PCM)" = 100 ] && grep -q 'slave.pcm "hw:CARD=DAC"' /tmp/asound.conf &&
	ok "direct after a replug: the DAC's volume at full again" || bad "direct after a replug" "$(cat /tmp/mix/DAC/PCM)"
bash $A set direct=no 2>/dev/null

# The mixer at 48 kHz (mixer_rate=48000), the DAC taking it: 4800-frame periods, the same time.
# Back to 44.1 kHz. And on the OpenFrame's own card too.
bash $A set mixer_rate=48000 2>/dev/null
[ "$(setting mixer_rate)" = 48000 ] && grep -q 'rate 48000' /tmp/asound.conf && grep -q 'period_size 4800' /tmp/asound.conf && grep -qx $'\tipc_key 314209600' /tmp/asound.conf &&
	bash $A status | grep -qx mixer_rate=48000 && block alert_mixer | grep -q 'rate 48000' && block alert_mixer | grep -qx $'\tipc_key 314109600' &&
	ok "mixer_rate=48000: the DAC mixed at 48 kHz, 4800-frame periods, its memory by a key of its own; an alarm's mixer the OpenFrame's own at 48 kHz too" ||
	bad "mixer_rate=48000" "$(setting mixer_rate); $(cat /tmp/asound.conf)"
bash $A set output=builtin 2>/dev/null
grep -q 'hw:CARD=MID' /tmp/asound.conf && grep -q 'rate 48000' /tmp/asound.conf && ok "and the OpenFrame's own at 48 kHz" || bad "the OpenFrame's own at 48 kHz" "$(cat /tmp/asound.conf)"
bash $A set output=08bb:2704 mixer_rate=44100 2>/dev/null
grep -q 'rate 44100' /tmp/asound.conf && grep -q 'period_size 4410' /tmp/asound.conf && bash $A status | grep -qx mixer_rate=44100 &&
	ok "mixer_rate=44100: back to 44.1 kHz" || bad "back to 44.1 kHz" "$(cat /tmp/asound.conf)"
# A DAC whose rates are a range ("8000 - 96000 (continuous)"): mixed at 44.1 kHz, not its lowest
sed -i 's/Rates: 32000, 44100, 48000/Rates: 8000 - 96000 (continuous)/' /tmp/proc/card1/stream0
bash $A apply 2>/dev/null
grep -q 'rate 44100' /tmp/asound.conf && grep -q 'period_size 4410' /tmp/asound.conf && ok "a DAC with a range of rates: mixed at 44.1 kHz" ||
	bad "a range of rates" "$(cat /tmp/proc/card1/stream0; cat /tmp/asound.conf)"
sed -i 's/Rates: 8000 - 96000 (continuous)/Rates: 32000, 44100, 48000/' /tmp/proc/card1/stream0
bash $A set mixer_rate=96000 >/dev/null 2>&1 && bad "mixer_rate other than 44100 or 48000 refused" || ok "mixer_rate other than 44100 or 48000 refused"
echo 60 > /tmp/mix/DAC/PCM

# Direct is each DAC's own: one going direct doesn't make another, chosen after it, go
# direct at full volume; going back to the first, it's direct again.
mkdir -p /tmp/mix/Audio; echo 40 > /tmp/mix/Audio/PCM
cards mid dac1 other2
bash $A set output=08bb:2704 direct=yes 2>/dev/null
bash $A set output=0d8c:0014 2>/dev/null
[ "$(setting direct)" = 08bb:2704 ] && [ "$(pcm)" = hw:CARD=Audio ] && conf | grep -q dmix && [ "$(cat /tmp/mix/Audio/PCM)" = 40 ] &&
	bash $A status | grep -qx direct=no && ok "direct for one DAC: another chosen after it is mixed, its volume as it was" ||
	bad "direct for one DAC, another chosen" "$(setting direct); $(cat /tmp/mix/Audio/PCM)
$(cat /tmp/asound.conf)"
bash $A set output=08bb:2704 2>/dev/null
grep -q 'slave.pcm "hw:CARD=DAC"' /tmp/asound.conf && [ "$(cat /tmp/mix/DAC/PCM)" = 100 ] &&
	ok "and back to the first: direct again, at full" || bad "back to the direct DAC" "$(cat /tmp/asound.conf)"
bash $A set output=0d8c:0014 direct=yes 2>/dev/null
[ "$(setting direct)" = "08bb:2704 0d8c:0014" ] && ok "both direct: direct=08bb:2704 0d8c:0014" || bad "both direct" "$(setting direct)"
bash $A set direct=no 2>/dev/null
[ "$(setting direct)" = 08bb:2704 ] && conf | grep -q dmix && ok "direct=no for the output's DAC alone" || bad "direct=no for one" "$(setting direct)"
# audio.txt from before, direct=yes: the output's DAC's, and written so as another's chosen.
sed -i 's/^direct=.*/direct=yes/; s/^output=.*/output=08bb:2704/' $T
bash $A apply 2>/dev/null
grep -q 'slave.pcm "hw:CARD=DAC"' /tmp/asound.conf && ok "direct=yes from before: the output's DAC goes direct" || bad "direct=yes from before" "$(cat /tmp/asound.conf)"
bash $A set output=0d8c:0014 2>/dev/null
[ "$(setting direct)" = 08bb:2704 ] && grep -q dmix /tmp/asound.conf && ok "and is written as that DAC's as another is chosen" || bad "direct=yes from before, another chosen" "$(setting direct)"
# A new DAC plugged in: not direct, whatever the others are.
rm -f /tmp/state/seen; echo 08bb:2704 > /tmp/state/seen
cards mid dac1
bash $A hotplug 2>/dev/null
cards mid dac1 other2
bash $A hotplug 2>/dev/null
[ "$(setting output)" = 0d8c:0014 ] && [ "$(setting direct)" = 08bb:2704 ] && grep -q dmix /tmp/asound.conf &&
	ok "a new DAC: the output, mixed; the other DAC still direct" || bad "a new DAC beside a direct one" "$(setting output) $(setting direct)"
bash $A set output=08bb:2704 2>/dev/null; bash $A set direct=no 2>/dev/null
cards mid dac1
bash $A set output=builtin direct=yes >/dev/null 2>&1 && bad "direct for the OpenFrame's own refused" || ok "direct for the OpenFrame's own refused"
bash $A set output=builtin alarms=yes >/dev/null 2>&1 && bad "alarms= for the OpenFrame's own refused" || ok "alarms= for the OpenFrame's own refused"

# The OpenFrame's own chosen with the DAC in: kept, through a hotplug.
bash $A set output=builtin 2>/dev/null
bash $A hotplug 2>/dev/null
[ "$(pcm)" = hw:CARD=MID ] && [ "$(setting output)" = builtin ] && ok "the OpenFrame's own chosen with the DAC in: it stays" || bad "builtin chosen" "$(setting output)"
grep -q "^## Audio" $T && grep -q "^# The DACs that get the audio direct" $T && ok "audio.txt keeps its notes" || bad "audio.txt keeps its notes" "$(cat $T)"

# A DAC with no volume control: a software one.
rm /tmp/mix/DAC/PCM; echo none > /tmp/mix/DAC/Switch
bash $A set output=08bb:2704 2>/dev/null
grep -q 'type softvol' /tmp/asound.conf && grep -q 'name "OpenFrame"' /tmp/asound.conf && bash $A status | grep -qx mixer=OpenFrame &&
	sed -n '/^pcm.playback {/,/^}/p' /tmp/asound.conf | grep -q 'slave.pcm "openframe_volume"' &&
	ok "a DAC with no volume control: a software one, behind Playback" || bad "no volume control" "$(cat /tmp/asound.conf)"
bash $A set alarms=yes 2>/dev/null
block alert_dac | grep -q 'slave.pcm "openframe_volume"' && ok "and alarms through it: at its software volume, past Playback" || bad "alarms through a DAC with a software volume" "$(cat /tmp/asound.conf)"
bash $A set alarms=no 2>/dev/null
[ "$(cat /tmp/mix/DAC/OpenFrame 2>/dev/null)" = 25 ] && ok "made straight away (not at full when something first plays), at 25%" ||
	bad "the software control made at once, low" "$(ls /tmp/mix/DAC; cat /tmp/mix/DAC/OpenFrame 2>&1)"
bash $A set direct=yes 2>/dev/null
bash $A status | grep -qx mute= && ok "direct, with no control of its own: nothing an alarm can mute it by" || bad "direct, no control" "$(bash $A status)"
bash $A set direct=no 2>/dev/null
rm -f /tmp/mix/DAC/OpenFrame /tmp/mix/DAC/Playback /tmp/mix/DAC/Switch
echo 40 > /tmp/mix/DAC/PCM

# A unit whose only card is a DAC (the OpenFrame's own turned off): that, whatever's asked.
bash $A set output=builtin 2>/dev/null
cards dac0
bash $A apply 2>/dev/null
[ "$(pcm)" = hw:CARD=DAC ] && grep -qx $'\tipc_key 314108820' /tmp/asound.conf && ! grep -q 'pcm.alert' /tmp/asound.conf && bash $A status | grep -qx alert=no && ok "only a DAC: that, and no alert device" || bad "only a DAC" "$(cat /tmp/asound.conf)"

# The OpenFrame 2's own DECT base (mono, 16 kHz): not an output, nor a new DAC to switch to.
rm -f /tmp/state/seen
bash $A set output=builtin 2>/dev/null
cards mid vega1
out=$(bash $A hotplug 2>&1)
[ "$(pcm)" = hw:CARD=MID ] && [ "$(setting output)" = builtin ] && ! bash $A status | grep -q '^card=USB' &&
	ok "the OF2's DECT base (mono, 16 kHz): not a DAC" || bad "the OF2's DECT base" "$out
$(bash $A status)"
cards mid vega1 dac2
bash $A hotplug 2>/dev/null
[ "$(setting output)" = 08bb:2704 ] && ok "and a real DAC beside it still is" || bad "a DAC beside the DECT base" "$(setting output)"

# An M2Tech hiFace DAC (a North Star), with a driver of its own and no stream0 or usbid: a DAC
# by its USB ids in sysfs, never a second OpenFrame's own; mixed in the S32_LE it takes, with
# a software volume (it has no control of its own), in periods its small buffer holds;
# chosen, direct, and back.
rm -f /tmp/state/seen /tmp/mix/Star/*
bash $A set output=builtin 2>/dev/null
cards mid star1
st=$(bash $A status)
grep -qx 'card=Star usb 04b4:931b North Star' <<< "$st" && [ "$(grep -c '^card=.* builtin ' <<< "$st")" = 1 ] &&
	ok "a hiFace DAC (North Star): a USB DAC by its sysfs ids, the OpenFrame's own listed once" || bad "a hiFace DAC listed" "$st"
out=$(bash $A hotplug 2>&1)
[ "$(setting output)" = 04b4:931b ] && [ "$(pcm)" = hw:CARD=Star ] && block mixer | grep -q 'format S32_LE' && block mixer | grep -q 'rate 44100' &&
	block mixer | grep -q 'period_size 1764' && block mixer | grep -q 'buffer_size 7056' && grep -q 'name "OpenFrame"' /tmp/asound.conf && [ "$(cat /tmp/mix/Star/OpenFrame 2>/dev/null)" = 25 ] &&
	bash $A status | grep -qx kind=usb && bash $A status | grep -qx usbid=04b4:931b &&
	ok "and new to the unit: the output, mixed in S32_LE at 44.1 kHz in periods its 64 KiB buffer holds four of, a software volume at 25%" || bad "a new hiFace DAC" "$out
$(cat /tmp/asound.conf; ls /tmp/mix/Star)"
bash $A set mixer_rate=48000 2>/dev/null
block mixer | grep -q 'rate 48000' && block mixer | grep -q 'format S32_LE' && block mixer | grep -q 'period_size 1920' && block mixer | grep -q 'buffer_size 7680' && ok "the hiFace at 48 kHz" || bad "the hiFace at 48 kHz" "$(cat /tmp/asound.conf)"
bash $A set mixer_rate=44100 2>/dev/null
bash $A set direct=yes 2>/dev/null
grep -q 'slave.pcm "hw:CARD=Star"' /tmp/asound.conf && ! conf | grep -q dmix && [ "$(setting direct)" = 04b4:931b ] &&
	ok "the hiFace direct: plug straight to it" || bad "the hiFace direct" "$(cat /tmp/asound.conf)"
bash $A set direct=no 2>/dev/null
bash $A set output=builtin 2>/dev/null
[ "$(pcm)" = hw:CARD=MID ] && bash $A set output=04b4:931b 2>/dev/null && [ "$(pcm)" = hw:CARD=Star ] &&
	ok "the OpenFrame's own chosen, then the hiFace again (as Settings asks)" || bad "choosing between them" "$(cat /tmp/asound.conf)"
# A USB card with a driver of its own and formats unknown: not offered, and not the OpenFrame's own either
bash $A set output=builtin 2>/dev/null
cards mid caiaq1
st=$(bash $A status)
! grep -q '^card=A4DJ' <<< "$st" && [ "$(grep -c '^card=' <<< "$st")" = 1 ] && grep -qx output=MID <<< "$st" &&
	ok "a USB card whose formats aren't known: not offered, nor taken for the OpenFrame's own" || bad "a USB card of unknown formats" "$st"
cards mid
bash $A apply 2>/dev/null

# Something playing when the output changes: services start again (playing the new way);
# Sprite's apps are listed for Sprite; Sprite itself and a program run in a login are left.
rm -rf /tmp/procfs /tmp/restarts
player 101 /system.slice/shairport-sync.service
player 102 /system.slice/sprite-app-radio.service
player 103 /system.slice/sprite.service
player 104 /user.slice/user-1000.slice/session-3.scope
mkdir -p /tmp/procfs/105/fd; ln -sf /dev/snd/controlC0 /tmp/procfs/105/fd/4; echo "0::/system.slice/other.service" > /tmp/procfs/105/cgroup
cards mid dac1
bash $A set output=08bb:2704 2>/dev/null
[ "$(cat /tmp/restarts 2>/dev/null)" = "systemctl --no-block restart shairport-sync.service" ] &&
	ok "the output changed: a service playing is restarted, and only that" || bad "what's restarted" "$(cat /tmp/restarts 2>&1)"
st=$(bash $A status)
grep -qx holder=sprite-app-radio.service <<< "$st" && grep -qx holder=- <<< "$st" && ! grep -q holder=other <<< "$st" &&
	ok "status lists what's playing (for Sprite's apps)" || bad "status lists what's playing" "$st"
rm -f /tmp/restarts
bash $A apply 2>/dev/null
[ ! -e /tmp/restarts ] && ok "nothing changed: nothing restarted" || bad "nothing changed: nothing restarted" "$(cat /tmp/restarts)"
rm -rf /tmp/procfs

# The DAC unplugged while it plays: its device node is gone, so the player's link to it
# reads "... (deleted)". It's still found, and restarted to play from the speaker.
rm -rf /tmp/procfs /tmp/restarts
mkdir -p /tmp/procfs/106/fd; ln -sf "/dev/snd/pcmC2D0p (deleted)" /tmp/procfs/106/fd/5
echo "0::/system.slice/shairport-sync.service" > /tmp/procfs/106/cgroup
cards mid
bash $A set output=builtin 2>/dev/null
[ "$(cat /tmp/restarts 2>/dev/null)" = "systemctl --no-block restart shairport-sync.service" ] &&
	ok "a DAC unplugged while playing: the player is still found and restarted" || bad "a player of an unplugged DAC" "$(cat /tmp/restarts 2>&1)"
rm -rf /tmp/procfs /tmp/restarts

# What set doesn't know.
cp $T /tmp/before
bash $A set output=hdmi >/dev/null 2>&1 && bad "set refuses an output it doesn't know" || ok "set refuses an output it doesn't know"
bash $A set direct=maybe >/dev/null 2>&1 && bad "and a direct that isn't yes or no" || ok "and a direct that isn't yes or no"
cmp -s $T /tmp/before && ok "changing nothing" || bad "changing nothing"

echo
[ "$FAILS" -eq 0 ] && echo "all passed" || echo "$FAILS failed"
exit "$FAILS"
