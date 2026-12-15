#!/bin/bash
# test_of_update.sh: of-update (overlay-debian-trixie/usr/local/sbin/of-update), the automatic
# updates, against stand-ins for apt-get, of-update-apt and systemctl: a catch-up does
# nothing after a recent update and runs after an old one; everything is downloaded before
# anything is installed; nothing waiting means no downloads; failures are recorded;
# status says what Sprite needs; a restart waits while an update is being installed; "now"
# doesn't look again just after a look; the night's run restarts when one's needed; the
# system check at its end puts damaged packages right and restarts for damaged records (not onto
# them, not twice for the same, and with Python put right if the check can't run); and the
# owner's time (updates.txt) sets the night timer.
# It needs root, /run and /var/lib, so it runs itself in a Debian Trixie container (Docker)
# unless it's root already:
#   bash tests/test_of_update.sh
# Prints one line per case; exits non-zero if any case fails.
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
if [ "$(id -u)" -ne 0 ] || [ ! -e /.dockerenv ]; then
	exec docker run --rm -v "$HERE:/src:ro" debian:trixie bash /src/tests/test_of_update.sh
fi

FAILS=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; [ -n "${2:-}" ] && sed 's/^/       /' <<< "$2" | tail -10; FAILS=$((FAILS + 1)); }

U=/usr/local/sbin/of-update
install -m 755 /src/overlay-debian-trixie/usr/local/sbin/of-update "$U"
mkdir -p /stub
CALLS=/tmp/calls
# Stand-ins: each says it was called (and with what) in $CALLS. PENDING is how many updates
# of-update-apt's plan finds; UU_FAIL makes its downloads fail, INSTALL_FAIL its installing;
# UPDATE_FAIL makes the lists fail. (of-update-apt itself is tested against real apt in
# test_of_update_apt.sh.)
cat > /stub/apt-get <<'EOF'
#!/bin/bash
echo "apt-get $*" >> /tmp/calls
# BROKEN: a package half installed (apt-get check fails) until "-f install" puts it right;
# BROKEN_REMOVES: putting it right would remove a package
case " $* " in
	*" check "*) [ -e /tmp/BROKEN ] && { echo "E: Unmet dependencies."; exit 100; }; exit 0 ;;
	*" -s "*" -f install "*)
		[ -e /tmp/BROKEN_REMOVES ] && echo "Remv $(cat /tmp/BROKEN_REMOVES) [1]"
		echo "Inst openframe-scripts [1] (2 OpenFrame:trixie [all])"; exit 0 ;;
	*" -f install "*) rm -f /tmp/BROKEN; exit 0 ;;
	# KEPT_REMOVES: what installing a kept-back update would remove
	*" -s "*" install "*)
		[ -e /tmp/KEPT_REMOVES ] && echo "Remv $(cat /tmp/KEPT_REMOVES) [1]"
		echo "Inst ${*##* } [1] (2 OpenFrame:trixie [all])"; exit 0 ;;
	*" --reinstall "*) [ -e /tmp/REINSTALL_FAIL ] && { echo "E: Failed to fetch"; exit 100; }; exit 0 ;;
	*" -y "*" install "*) for p in ${*##*install }; do printf '%s\t2\n' "$p" >> /tmp/INSTALLED; done; exit 0 ;;
	*" update "*)
		[ -e /tmp/UPDATE_FAIL ] && { echo "E: Failed to fetch http://deb.debian.org/dists/trixie/InRelease"
			echo "E: Some index files failed to download. They have been ignored, or old ones used instead."; exit 100; }
		[ -e /tmp/NO_TESTING ] && { echo "E: The repository 'https://kernel.openbeak.net trixie-testing Release' does not have a Release file."
			echo "E: Some index files failed to download. They have been ignored, or old ones used instead."; exit 100; }
		exit 0 ;;
	*" -s "*) # as apt prints them: the first is one of ours, the rest Debian's
		for i in $(seq 1 "$(cat /tmp/PENDING 2>/dev/null || echo 0)"); do
			if [ $i = 1 ]; then echo "Inst pkg$i [1] (2 OpenFrame Linux:trixie [all])"
			elif [ $i = 3 ] && [ -e /tmp/TIERS ]; then echo "Inst openframe-firmware [1] (2 OpenFrame:trixie [i386])"
			elif [ $i = 4 ] && [ -e /tmp/TIERS ]; then echo "Inst ofapp-clock [1] (2 OpenFrame Apps:trixie [all])"
			else echo "Inst pkg$i [1] (2 Debian:13.8/stable, Debian-Security:13/stable-security [i386]) []"; fi
		done
		[ -e /tmp/WITH_BASH ] && echo "Inst bash [1] ($(dpkg-query -W -f='${Version}' bash) Debian:13.8/stable [i386])" ;;
	*" --print-uris "*" download "*) # where a package comes from: a repository in /tmp/repo
		p="${*##* }"; echo "'file:///tmp/repo/pool/${p%%=*}_2_all.deb' ${p%%=*}_2_all.deb 1000 SHA256:x" ;;
	*" --print-uris "*)
		for i in $(seq 1 "$(cat /tmp/PENDING 2>/dev/null || echo 0)"); do echo "'http://x/pkg${i}_2_i386.deb' pkg${i}_2_i386.deb 1000 SHA256:x"; done ;;
esac
exit 0
EOF
cat > /stub/of-update-apt <<'EOF'
#!/bin/bash
echo "of-update-apt $* state=$(sed -n 's/^state=//p' /run/of-update/state)" >> /tmp/calls
L=/var/lib/of-update/pending.list H=/var/lib/of-update/held.list
mkdir -p /var/lib/of-update
# lists: as apt-get update --error-on=any said it (UPDATE_FAIL: unreachable; NO_TESTING: a testing suite not there yet), its percent in the state file
if [ "$1" = lists ]; then
	[ -e /tmp/SLOW ] && sleep 4
	[ -e /tmp/LISTS_CRASH ] && { printf 'Traceback (most recent call last):\n  File "of-update-apt", line 1\nMemoryError\n'; exit 1; }
	[ -e /tmp/UPDATE_FAIL ] && { echo "E: Failed to fetch http://deb.debian.org/dists/trixie/InRelease"
		echo "E: Some index files failed to download. They have been ignored, or old ones used instead."; exit 100; }
	[ -e /tmp/NO_TESTING ] && { echo "E: Failed to fetch https://kernel.openbeak.net/dists/trixie-testing/InRelease  404  Not Found"
		echo "E: Some index files failed to download. They have been ignored, or old ones used instead."; exit 100; }
	echo "percent=42" >> /run/of-update/state; cp /run/of-update/state /tmp/state-seen
	exit 0
fi
# The plan, as of-update-apt writes it: the first update one of ours, the rest Debian's (TIERS:
# the third the firmware, the fourth an app); UU_KEEP's held back when what it would remove
# (KEPT_REMOVES) isn't only apps
: > $L.new; : > $H.new
for i in $(seq 1 "$(cat /tmp/PENDING 2>/dev/null || echo 0)"); do
	p=pkg$i t=debian
	[ $i = 1 ] && t=openframe
	[ $i = 3 ] && [ -e /tmp/TIERS ] && p=openframe-firmware t=firmware
	[ $i = 4 ] && [ -e /tmp/TIERS ] && p=ofapp-clock t=apps
	if [ "$p" = "$(cat /tmp/UU_KEEP 2>/dev/null)" ] && [[ $(cat /tmp/KEPT_REMOVES) != ofapp-* ]]; then
		printf '%s\tit would remove %s\n' $p "$(cat /tmp/KEPT_REMOVES)" >> $H.new; continue
	fi
	printf '%s\t2\t%s\t1000\t%s_2_i386.deb\t1\tfile:///tmp/repo/pool/%s_2_all.deb\n' $p $t $p $p >> $L.new
done
[ -e /tmp/WITH_BASH ] && printf 'bash\t%s\tdebian\t0\tbash.deb\t1\t\n' "$(dpkg-query -W -f='${Version}' bash)" >> $L.new
mv $L.new $L; mv $H.new $H
[ "$1" = plan ] && exit 0
# (downloading, then installing, as of-update-apt sets them)
[ -s $L ] && sed -i 's/^state=.*/state=downloading/' /run/of-update/state
[ -e /tmp/UU_HOLD ] && sleep 3
[ -e /tmp/UU_FAIL ] && exit 1
[ -e /tmp/INSTALL_FAIL ] && exit 2
# installed: what was planned is in (the dpkg-query stand-in says so); an app it removed, said
[ -s $L ] && { cut -f1,2 $L > /tmp/INSTALLED; echo 0 > /tmp/PENDING; }
rm -f /var/lib/of-update/apps-removed
[ -e /tmp/UU_KEEP ] && [[ $(cat /tmp/KEPT_REMOVES) == ofapp-* ]] && cat /tmp/KEPT_REMOVES > /var/lib/of-update/apps-removed
exit 0
EOF
cat > /stub/dpkg-query <<'EOF'
#!/bin/bash
# After the stand-in unattended-upgrade has "installed" things (/tmp/INSTALLED: package, tab,
# version), their versions, as of-update asks for them; before, the real dpkg-query.
# PYPKGS: Python's packages as installed, for of-update's reinstall_python
case " $* " in *" python3-minimal "*) [ -e /tmp/PYPKGS ] && { cat /tmp/PYPKGS; exit 0; } ;; esac
[ -s /tmp/INSTALLED ] || exec /usr/bin/dpkg-query "$@"
both=no
for n in "$@"; do case "$n" in *'${Package}'*) both=yes ;; esac; done
for n in "$@"; do
	case "$n" in -*) continue ;; esac
	if [ $both = yes ]; then grep "^$n	" /tmp/INSTALLED | sed "s/\$/	$(cat /tmp/STATUS 2>/dev/null || echo 'ii ')/"
	else grep "^$n	" /tmp/INSTALLED | cut -f2 | tr -d '\n'; fi
done
EOF
cat > /stub/systemctl <<'EOF'
#!/bin/bash
echo "systemctl $*" >> /tmp/calls
# FLASHING: OpenFrame Flash at work (a oneshot: activating)
[ "$*" = "show -p ActiveState --value of-flash.service" ] && { [ -e /tmp/FLASHING ] && echo activating || echo inactive; }
exit 0
EOF
cat > /stub/curl <<'EOF'
#!/bin/bash
# file:// only (the container has no curl): -o <file> <url>
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift 2 ;; -*) shift ;; *) url="$1"; shift ;; esac; done
src="${url#file://}"; [ -f "$src" ] || exit 22; cp "$src" "$out"
EOF
cat > /stub/timeout <<'EOF'
#!/bin/bash
shift; exec "$@"
EOF
# date: the time of day a night's run sees (it's only a night's run near the owner's time) is
# /tmp/CLOCK's, or 03:05; anything else is the real date's.
cat > /stub/date <<'EOF'
#!/bin/sh
hm=$(cat /tmp/CLOCK 2>/dev/null || echo 03:05)
case "$*" in
	+%H) echo "${hm%%:*}" ;;
	+%M) echo "${hm##*:}" ;;
	+%H:%M) echo "$hm" ;;
	*) exec /usr/bin/date "$@" ;;
esac
EOF
chmod 755 /stub/*
export PATH="/stub:$PATH" OF_UPDATE_APT=/stub/of-update-apt
STATUS=/var/lib/of-update/status
reset() { rm -f /tmp/calls /tmp/PENDING /tmp/UU_FAIL /tmp/INSTALL_FAIL /tmp/UPDATE_FAIL /tmp/LISTS_CRASH /tmp/UU_HOLD /tmp/WITH_BASH /tmp/INSTALLED /tmp/STATUS /tmp/TIERS /run/reboot-required /run/reboot-required.pkgs; touch /tmp/calls
	# (the last look long ago: "now" looks again)
	[ -f "$STATUS" ] && sed -i "s/^checked=.*/checked=1/" "$STATUS"; }
field() { "$U" status | sed -n "s/^$1=//p"; }

# Nothing waiting: the lists, no downloads, a good run recorded.
reset
"$U" run night >/dev/null 2>&1
[ "$(field result)" = ok ] && [ -n "$(field last)" ] && [ "$(field pending)" = 0 ] && [ ! -s /tmp/INSTALLED ] &&
	ok "nothing waiting: no downloads, a good run" || bad "nothing waiting: no downloads, a good run" "$(cat /tmp/calls; "$U" status)"
[ "$(field state)" = idle ] && ok "idle afterwards" || bad "idle afterwards" "$("$U" status)"

# A catch-up just after: nothing at all.
reset
"$U" run catchup >/dev/null 2>&1
# (but ask apt whether anything's half installed, which changes nothing)
[ -z "$(grep -v '^apt-get check ' /tmp/calls)" ] && ok "a catch-up after a recent update does nothing" || bad "a catch-up after a recent update does nothing" "$(cat /tmp/calls)"

# A day later: it runs, downloads before installing, and the count goes to 0.
reset
sed -i "s/^last=.*/last=$(( $(date +%s) - 25 * 3600 ))/" "$STATUS"
echo 3 > /tmp/PENDING
"$U" run catchup >/dev/null 2>&1
grep -q "^of-update-apt lists" /tmp/calls && ok "an old update is caught up" || bad "an old update is caught up" "$(cat /tmp/calls)"
[ "$(grep of-update-apt /tmp/calls)" = "$(printf 'of-update-apt lists state=checking\nof-update-apt upgrade state=preparing')" ] && [ "$(wc -l < /tmp/INSTALLED)" = 3 ] &&
	ok "the lists, then worked out, downloaded and installed in one go" || bad "the lists, then worked out, downloaded and installed in one go" "$(cat /tmp/calls)"
[ "$(field pending)" = 0 ] && [ "$(field result)" = ok ] && (( $(date +%s) - $(field last) < 60 )) &&
	ok "and the run is recorded" || bad "and the run is recorded" "$("$U" status)"
grep -q "apt-get clean" /tmp/calls && ok "the downloads are cleared away" || bad "the downloads are cleared away" "$(cat /tmp/calls)"

# Not while OpenFrame Flash is at work.
rm -f /tmp/calls; touch /tmp/FLASHING
"$U" run now >/dev/null 2>&1
rm -f /tmp/FLASHING
! grep -q "of-update-apt" /tmp/calls &&
	ok "no update while OpenFrame Flash is at work" || bad "no update while OpenFrame Flash is at work" "$(cat /tmp/calls)"

# Unreachable servers, and updates that don't install: recorded, the last good run kept.
reset
LAST=$(field last)
touch /tmp/UPDATE_FAIL
sed -i 's/sleep 60/sleep 0/' "$U" # (no waiting between tries here)
"$U" run now >/dev/null 2>&1 && bad "unreachable servers fail" || ok "unreachable servers fail"
[ "$(field result)" = failed ] && [ "$(field message)" = "the update servers couldn't be reached" ] && [ "$(field last)" = "$LAST" ] &&
	ok "and say so, keeping the last good run" || bad "and say so, keeping the last good run" "$("$U" status)"
[ "$(grep -c "^of-update-apt lists" /tmp/calls)" = 3 ] && ok "after three tries" || bad "after three tries" "$(cat /tmp/calls)"
# a check that reaches them afterwards clears it (the failure was only about reaching them),
# keeping the last good run; the updates found are what's shown
rm -f /tmp/UPDATE_FAIL
echo 3 > /tmp/PENDING
"$U" check >/dev/null 2>&1
[ "$(field result)" != failed ] && [ -z "$(field message)" ] && [ "$(field pending)" = 3 ] && [ "$(field last)" = "$LAST" ] &&
	ok "a check that reaches the servers clears their failure" || bad "a check that reaches the servers clears their failure" "$("$U" status)"
# a crash fetching the lists (no E: lines, not exit 100) is a failure, not "only a testing suite missing"
reset
LAST=$(field last)
touch /tmp/LISTS_CRASH
"$U" run now >/dev/null 2>&1 && bad "a crash fetching the lists fails" || ok "a crash fetching the lists fails"
[ "$(field result)" = failed ] && [ "$(field last)" = "$LAST" ] && ! grep -q "^of-update-apt upgrade" /tmp/calls &&
	ok "and isn't taken for an update" || bad "and isn't taken for an update" "$("$U" status; cat /tmp/calls)"
reset
echo 2 > /tmp/PENDING
touch /tmp/UU_FAIL
"$U" run now >/dev/null 2>&1
[ "$(field result)" = failed ] && [ "$(field state)" = idle ] && [ "$(field message)" = "the updates couldn't all be downloaded" ] &&
	ok "a failed download is recorded, and it's idle again" || bad "a failed download is recorded, and it's idle again" "$("$U" status)"
reset
echo 2 > /tmp/PENDING
touch /tmp/INSTALL_FAIL
"$U" run now >/dev/null 2>&1
[ "$(field result)" = failed ] && [ "$(field message)" = "some updates didn't install" ] && [ "$(field pending)" = 2 ] &&
	ok "a failed install is recorded, the updates still waiting" || bad "a failed install is recorded, the updates still waiting" "$("$U" status)"
rm -f /tmp/INSTALL_FAIL
"$U" check >/dev/null 2>&1
[ "$(field result)" = failed ] && [ "$(field message)" = "some updates didn't install" ] &&
	ok "but a check leaves any other failure" || bad "but a check leaves any other failure" "$("$U" status)"
reset
"$U" run now >/dev/null 2>&1
[ "$(field result)" = ok ] && [ -z "$(field message)" ] && ok "a good run clears the failure" || bad "a good run clears the failure" "$("$U" status)"

# An update unpacked but not configured yet is half in: partial=, not done.
reset
echo 1 > /tmp/PENDING
"$U" check >/dev/null 2>&1
cut -f1,2 /var/lib/of-update/pending.list > /tmp/INSTALLED
echo "iU " > /tmp/STATUS
[ "$("$U" status | sed -n 's/^partial=//p')" = 1 ] && "$U" status | grep -q '^item=pkg1 2 openframe 0 ' && "$U" status | grep -qx 'now=pkg1' &&
	ok "an unpacked update is half in" || bad "an unpacked update is half in" "$("$U" status)"
echo "ii " > /tmp/STATUS
[ "$("$U" status | sed -n 's/^partial=//p')" = 0 ] && "$U" status | grep -q '^item=pkg1 2 openframe 1 ' &&
	ok "and configured, it's in" || bad "and configured, it's in" "$("$U" status)"
rm -f /tmp/STATUS

# A testing suite that isn't there yet (a test unit before its repository's first testing
# publish) doesn't stop the rest.
reset
touch /tmp/NO_TESTING
"$U" check >/dev/null 2>&1 && [ "$(field result)" != failed ] && ok "a missing testing suite doesn't stop an update" ||
	bad "a missing testing suite doesn't stop an update" "$("$U" status)"
rm -f /tmp/NO_TESTING

# check: the lists and the count, nothing installed.
reset
echo 5 > /tmp/PENDING
"$U" check >/dev/null 2>&1
[ "$(field pending)" = 5 ] && ! grep -q "of-update-apt upgrade" /tmp/calls && ok "check counts without installing" || bad "check counts without installing" "$(cat /tmp/calls; "$U" status)"

# The list: each update, ours or Debian's, and whether it's in yet.
items=$("$U" status | sed -n 's/^item=//p')
[ "$(sed -n 1p <<< "$items")" = "pkg1 2 openframe 0 1" ] && [ "$(sed -n 2p <<< "$items")" = "pkg2 2 debian 0 1" ] && [ "$(wc -l <<< "$items")" = 5 ] &&
	ok "status lists the updates, ours marked" || bad "status lists the updates, ours marked" "$items"
reset
echo 5 > /tmp/PENDING
touch /tmp/TIERS
"$U" check >/dev/null 2>&1
items=$("$U" status | sed -n 's/^item=//p' | cut -d' ' -f1,3 | tr '\n' ,)
[ "$items" = "pkg1 openframe,pkg2 debian,openframe-firmware firmware,ofapp-clock apps,pkg5 debian," ] &&
	ok "the firmware and apps are tiers of their own" || bad "the firmware and apps are tiers of their own" "$items"
[ "$(field firmware)" = no ] && echo openframe-firmware > /run/reboot-required.pkgs && [ "$(field firmware)" = pending ] &&
	ok "status says when firmware will be flashed" || bad "status says when firmware will be flashed" "$("$U" status)"
reset
echo 1 > /tmp/PENDING
touch /tmp/WITH_BASH
"$U" check >/dev/null 2>&1
[ "$("$U" status | sed -n 's/^item=bash //p' | cut -d' ' -f3)" = 1 ] && ok "an update that's in is marked done" ||
	bad "an update that's in is marked done" "$("$U" status; cat /var/lib/of-update/pending.list)"

# What's new: the notes for a waiting update of ours, from its repository's news/, newer
# than the version in and no newer than the one waiting; Debian's get none.
reset
mkdir -p /tmp/repo/news
printf '3\tNot this one: newer than the update\n2\tNew in two\n2\tAlso in two\n1\tAlready in\n' > /tmp/repo/news/pkg1.news
printf 'pkg1\t1\n' > /tmp/INSTALLED
echo 2 > /tmp/PENDING
"$U" check >/dev/null 2>&1
news=$("$U" news)
[ "$(grep -c '^part=' <<< "$news")" = 1 ] && grep -qx 'part=pkg1 2 openframe' <<< "$news" &&
	ok "news names our waiting updates, not Debian's" || bad "news names our waiting updates, not Debian's" "$news"
[ "$(grep '^news=' <<< "$news" | cut -f2- | tr '\t\n' ':|')" = "2:New in two|2:Also in two|" ] &&
	ok "with the notes between the version in and the one waiting, in order" ||
	bad "with the notes between the version in and the one waiting, in order" "$news"
rm -rf /tmp/repo/news
"$U" check >/dev/null 2>&1
[ "$("$U" news | grep -c '^news=')" = 2 ] && ok "notes already fetched stay if the next fetch fails" ||
	bad "notes already fetched stay if the next fetch fails" "$("$U" news)"

# A restart: none needed, none; needed, yes; needed while installing, not yet.
reset
"$U" reboot >/dev/null 2>&1
! grep -q reboot /tmp/calls && ok "no restart unless one's needed" || bad "no restart unless one's needed" "$(cat /tmp/calls)"
echo linux-image-x > /run/reboot-required.pkgs; touch /run/reboot-required
[ "$(field restart)" = yes ] && ok "status says a restart is needed" || bad "status says a restart is needed" "$("$U" status)"
"$U" reboot >/dev/null 2>&1
grep -q "^systemctl reboot" /tmp/calls && ok "a needed restart happens" || bad "a needed restart happens" "$(cat /tmp/calls)"
reset
touch /run/reboot-required /tmp/UU_HOLD
echo 1 > /tmp/PENDING
"$U" run now >/dev/null 2>&1 &
RUN=$!
sleep 1.5
[ "$(field state)" = installing ] || [ "$(field state)" = downloading ] && ok "status shows the update while it runs" ||
	bad "status shows the update while it runs" "$("$U" status)"
"$U" reboot >/dev/null 2>&1
! grep -q "^systemctl reboot" /tmp/calls && ok "but not while an update is being installed" || bad "but not while an update is being installed" "$(cat /tmp/calls)"
"$U" after poweroff >/dev/null 2>&1 # waits for it
wait $RUN
tail -1 /tmp/calls | grep -q "^systemctl poweroff" && grep -q "of-update-apt upgrade" /tmp/calls &&
	ok "'after poweroff' waits for the update, then switches off" || bad "'after poweroff' waits for the update, then switches off" "$(cat /tmp/calls)"

# "now" just after a look: no second look, straight to getting ready.
reset
"$U" check >/dev/null 2>&1
: > /tmp/calls
echo 1 > /tmp/PENDING
"$U" run now >/dev/null 2>&1
! grep -q "^of-update-apt lists" /tmp/calls && grep -q "of-update-apt upgrade" /tmp/calls &&
	ok "Update now just after Check now doesn't look again" || bad "Update now just after Check now doesn't look again" "$(cat /tmp/calls)"
grep -q "state=checking" /tmp/calls && bad "and never says it's checking" "$(cat /tmp/calls)" || ok "and never says it's checking"

# ... unless the sources have changed since the look (made a test unit just now): it looks again.
reset
"$U" check >/dev/null 2>&1
sleep 1
mkdir -p /tmp/apt/sources.list.d; touch /tmp/apt/sources.list.d/openframe-testing.list
: > /tmp/calls
OF_UPDATE_APTSOURCES=/tmp/apt "$U" run now >/dev/null 2>&1
grep -q "^of-update-apt lists" /tmp/calls && ok "Update now looks again if the sources changed since Check now" ||
	bad "Update now looks again if the sources changed since Check now" "$(cat /tmp/calls)"
rm -rf /tmp/apt

# Half installed (a power cut part way, a full disk): a check says so (never "up to date"),
# Update now puts it right when that only takes installing, and leaves it when it would
# remove a package, saying so.
reset
touch /tmp/BROKEN
"$U" check >/dev/null 2>&1
[ "$("$U" status | sed -n 's/^result=//p')" = failed ] && "$U" status | grep -q "^message=.*didn't finish. Tap Try again and we'll finish it" &&
	ok "a check finds a package half installed: it says so, and that trying again puts it right" || bad "a check finds a package half installed" "$("$U" status)"
: > /tmp/calls
"$U" run now >/dev/null 2>&1
grep -q "^apt-get -y -q .* -f install" /tmp/calls && [ ! -e /tmp/BROKEN ] && [ "$("$U" status | sed -n 's/^result=//p')" = ok ] &&
	ok "Update now puts it right (installing what it needs), and carries on" || bad "Update now puts it right" "$(cat /tmp/calls; "$U" status)"
reset
touch /tmp/BROKEN; echo openframe-scripts > /tmp/BROKEN_REMOVES
: > /tmp/calls
"$U" run now >/dev/null 2>&1
! grep -q "^apt-get -y -q .* -f install" /tmp/calls && [ "$("$U" status | sed -n 's/^result=//p')" = failed ] &&
	"$U" status | grep -q "^message=.*we can't finish it by ourselves (it would remove openframe-scripts)" &&
	ok "but not when that would remove a system package: left, and said what" || bad "a fix that would remove a package" "$(cat /tmp/calls; "$U" status)"
reset
touch /tmp/BROKEN; echo ofapp-clock > /tmp/BROKEN_REMOVES
: > /tmp/calls
"$U" run now >/dev/null 2>&1
grep -q "^apt-get -y -q .* -f install" /tmp/calls && [ "$("$U" status | sed -n 's/^result=//p')" = ok ] &&
	"$U" status | grep -q "^notice=clock had to be removed to finish an update" &&
	ok "an app may be removed to put it right: done, and the app named" || bad "a fix removing an app" "$(cat /tmp/calls; "$U" status)"
rm -f /tmp/BROKEN /tmp/BROKEN_REMOVES

# An update that needs another package removed: never left as "1 update waiting" for ever.
# Installed if all it needs removed is an app; otherwise said why.
reset
echo 2 > /tmp/PENDING; echo pkg2 > /tmp/UU_KEEP; echo openframe-scripts > /tmp/KEPT_REMOVES
"$U" run now >/dev/null 2>&1
[ "$(field result)" = failed ] && field message | grep -q "^1 update can't be installed by itself: pkg2 (it would remove openframe-scripts)" &&
	! grep -q "^apt-get -y -q .* install pkg2" /tmp/calls &&
	ok "an update kept back that would remove a system package: said, with why, never done" || bad "a kept-back update" "$(cat /tmp/calls; "$U" status)"
reset
echo 2 > /tmp/PENDING; echo pkg2 > /tmp/UU_KEEP; echo ofapp-radio > /tmp/KEPT_REMOVES
"$U" run now >/dev/null 2>&1
grep -q "of-update-apt upgrade" /tmp/calls && grep -qx "pkg2	2" /tmp/INSTALLED && [ "$(field result)" = ok ] && [ "$(field pending)" = 0 ] &&
	field notice | grep -q "^radio had to be removed" &&
	ok "one that would remove only an app: installed, and the app named" || bad "a kept-back update removing an app" "$(cat /tmp/calls; "$U" status)"
rm -f /tmp/UU_KEEP /tmp/KEPT_REMOVES
# Left alone: the catch-up after a start puts it right, however recent the last update.
reset
"$U" run now >/dev/null 2>&1   # a good update just now: a catch-up would do nothing
touch /tmp/BROKEN
: > /tmp/calls
"$U" run catchup >/dev/null 2>&1
grep -q "^apt-get -y -q .* -f install" /tmp/calls && [ ! -e /tmp/BROKEN ] &&
	ok "left alone: the catch-up after a start puts it right, though the last update was recent" || bad "the catch-up puts it right" "$(cat /tmp/calls)"
rm -f /tmp/BROKEN

# The night's run restarts when an update needs it, even one from earlier, and even if it fails.
reset
"$U" run night >/dev/null 2>&1
! grep -q "^systemctl reboot" /tmp/calls && ok "the night's run: no restart unless one's needed" || bad "the night's run: no restart unless one's needed" "$(cat /tmp/calls)"
reset
echo linux-image-x > /run/reboot-required.pkgs; touch /run/reboot-required
"$U" run night >/dev/null 2>&1
tail -1 /tmp/calls | grep -q "^systemctl reboot" && ok "the night's run restarts for an earlier update" || bad "the night's run restarts for an earlier update" "$(cat /tmp/calls)"
# A night's run far from the owner's time (a unit that was off over it, its clock set as it starts) is a catch-up: no restart.
reset
echo linux-image-x > /run/reboot-required.pkgs; touch /run/reboot-required
echo 09:08 > /tmp/CLOCK; "$U" run night >/dev/null 2>&1; rm -f /tmp/CLOCK
! grep -q "^systemctl reboot" /tmp/calls && ok "a night's run hours from the owner's time doesn't restart" || bad "a night's run hours from the owner's time doesn't restart" "$(cat /tmp/calls)"
reset
mkdir -p /boot/settings; printf 'time=23:30\n' > /boot/settings/updates.txt
echo linux-image-x > /run/reboot-required.pkgs; touch /run/reboot-required
echo 00:10 > /tmp/CLOCK; "$U" run night >/dev/null 2>&1; rm -f /tmp/CLOCK /boot/settings/updates.txt
tail -1 /tmp/calls | grep -q "^systemctl reboot" && ok "but one just past midnight from 23:30 is the night's" || bad "but one just past midnight from 23:30 is the night's" "$(cat /tmp/calls)"
reset
touch /run/reboot-required /tmp/UPDATE_FAIL
"$U" run night >/dev/null 2>&1
tail -1 /tmp/calls | grep -q "^systemctl reboot" && ok "and when the servers can't be reached" || bad "and when the servers can't be reached" "$(cat /tmp/calls)"
reset
touch /run/reboot-required
"$U" run now >/dev/null 2>&1
! grep -q "^systemctl reboot" /tmp/calls && ok "Update now doesn't restart by itself" || bad "Update now doesn't restart by itself" "$(cat /tmp/calls)"

# The system check (verify, a stand-in here: VERIFY_RC is what it exits with, VERIFY_BAD the
# damaged.list it leaves): a package it finds damaged is installed again at its version, then
# checked again; damaged records restart the night's run, with the root marked as having errors.
cat > /stub/verify <<'VERIFY'
#!/bin/bash
echo "verify $*" >> /tmp/calls
mkdir -p /tmp/verifydir
# STILL_BAD: still damaged after being installed again; VERIFY_DETAIL: the damaged records it
# reports; VERIFY_RCS: exit codes for one run after another (then VERIFY_RC)
# VERIFY_INODES: how many damaged inodes it reports, VERIFY_CINODES how many of those the system
# needs, VERIFY_UNKNOWN groups it couldn't look at; VERIFY_CRIT: the damaged packages it calls
# critical; VERIFY_STALE: its results can't be kept (the status stays as it was)
if [ "$1 ${2:-}" = "check --packages" ]; then [ -e /tmp/STILL_BAD ] || { : > /tmp/verifydir/damaged.list; sed -i 's/^critical=.*/critical=/; s/^bad_packages=.*/bad_packages=/' /tmp/verifydir/status; }; exit 0; fi
# VERIFY_TORUN: the root read-only, so its results go in /run (root=readonly)
VD=/tmp/verifydir; [ -e /tmp/VERIFY_TORUN ] && VD=/tmp/runverify && mkdir -p "$VD"
if [ ! -e /tmp/VERIFY_STALE ]; then
cp /tmp/VERIFY_BAD $VD/damaged.list 2>/dev/null || : > $VD/damaged.list
if [ -e /tmp/VERIFY_DETAIL ]; then printf 'checked=%s\nmetadata=damaged\nmetadata_detail=%s\nmetadata_inodes=%s\nmetadata_critical=%s\nmetadata_unknown=%s\n' "$(date +%s)" "$(cat /tmp/VERIFY_DETAIL)" \
	"$(cat /tmp/VERIFY_INODES 2>/dev/null || echo 0)" "$(cat /tmp/VERIFY_CINODES 2>/dev/null || echo 0)" "$(cat /tmp/VERIFY_UNKNOWN 2>/dev/null || echo 0)" > $VD/status
else printf 'checked=%s\nmetadata=ok\nmetadata_inodes=0\n' "$(date +%s)" > $VD/status; fi
printf 'bad_packages=%s\ncritical=%s\n' "$(cut -f1 /tmp/VERIFY_BAD 2>/dev/null | sort -u | paste -sd' ')" "$(cat /tmp/VERIFY_CRIT 2>/dev/null)" >> $VD/status
[ -e /tmp/VERIFY_TORUN ] && echo root=readonly >> $VD/status
fi
if [ -s /tmp/VERIFY_RCS ]; then rc=$(head -1 /tmp/VERIFY_RCS); sed -i 1d /tmp/VERIFY_RCS; exit "$rc"; fi
exit "$(cat /tmp/VERIFY_RC 2>/dev/null || echo 0)"
VERIFY
chmod 755 /stub/verify
# MAXMOUNT: the root's maximum mount count, as dumpe2fs gives it
printf '#!/bin/bash\necho "Maximum mount count:      $(cat /tmp/MAXMOUNT 2>/dev/null || echo -1)"\n' > /stub/dumpe2fs; chmod 755 /stub/dumpe2fs
export OF_UPDATE_VERIFY=/stub/verify OF_UPDATE_VERIFYDIR=/tmp/verifydir OF_UPDATE_EXT4SYS=/tmp/ext4sys OF_UPDATE_RUNDIR=/tmp/runverify
# The start's id (the kernel's boot_id): newboot stands in for the OpenFrame starting again
export OF_UPDATE_BOOTID=/tmp/bootid; echo boot-1 > /tmp/bootid
newboot() { echo "boot-$(date +%s%N)" > /tmp/bootid; }
# sprite-ping: its messages allowed unless /tmp/PING_OFF; an event sent is noted in the calls
printf '#!/bin/bash\nif [ "$1" = allowed ]; then [ ! -e /tmp/PING_OFF ]; exit; fi\necho "ping $1" >> /tmp/calls\n' > /stub/ping; chmod 755 /stub/ping
export OF_UPDATE_PING=/stub/ping
BASHV=$(/usr/bin/dpkg-query -W -f='${Version}' bash)
FSDEV=$(findmnt -n -o SOURCE /); TRIG="/tmp/ext4sys/${FSDEV##*/}/trigger_fs_error"
vreset() { reset; rm -f /tmp/VERIFY_RC /tmp/VERIFY_BAD /tmp/VERIFY_RCS /tmp/VERIFY_DETAIL /tmp/VERIFY_INODES /tmp/VERIFY_CINODES /tmp/VERIFY_UNKNOWN /tmp/VERIFY_CRIT /tmp/VERIFY_STALE /tmp/VERIFY_TORUN /tmp/STILL_BAD /tmp/REINSTALL_FAIL /tmp/PYPKGS /tmp/MAXMOUNT /tmp/SLOW /run/reboot-required "$TRIG"; rm -rf /tmp/verifydir /tmp/runverify; mkdir -p "${TRIG%/*}"; }

vreset
"$U" run night >/dev/null 2>&1
grep -q "^verify check$" /tmp/calls && ! grep -q -- "--reinstall" /tmp/calls && ! grep -q "^systemctl reboot" /tmp/calls &&
	[ "$(grep -n '^verify check$' /tmp/calls | cut -d: -f1)" -gt "$(grep -n '^of-update-apt upgrade' /tmp/calls | cut -d: -f1)" ] &&
	ok "the night's run checks the system after the update; nothing damaged, nothing installed again" ||
	bad "the night's run checks the system after the update; nothing damaged, nothing installed again" "$(cat /tmp/calls)"

vreset; echo 1 > /tmp/VERIFY_RC; printf 'bash\t/usr/bin/bash\tzeros\n' > /tmp/VERIFY_BAD
"$U" run night >/dev/null 2>&1
grep -q "^apt-get install -y -q --reinstall bash=$BASHV$" /tmp/calls && grep -q "^verify check --packages bash$" /tmp/calls &&
	[ "$(grep -n -- '--reinstall' /tmp/calls | cut -d: -f1)" -gt "$(grep -n '^of-update-apt upgrade' /tmp/calls | cut -d: -f1)" ] &&
	! grep -q "^systemctl reboot" /tmp/calls &&
	ok "a damaged package goes in again at its version, after the upgrade, and is checked again" ||
	bad "a damaged package goes in again at its version, after the upgrade, and is checked again" "$(cat /tmp/calls)"

vreset; echo 2 > /tmp/VERIFY_RC
"$U" run night >/dev/null 2>&1
tail -1 /tmp/calls | grep -q "^systemctl reboot" && grep -q "damaged records" "$TRIG" 2>/dev/null &&
	ok "damaged records: the night's run restarts with the root marked for a full check" ||
	bad "damaged records: the night's run restarts with the root marked for a full check" "$(cat /tmp/calls)"

vreset; echo 2 > /tmp/VERIFY_RC; touch /tmp/UPDATE_FAIL
"$U" run night >/dev/null 2>&1; rm -f /tmp/UPDATE_FAIL
grep -q "^verify check$" /tmp/calls && ! grep -q "^of-update-apt upgrade" /tmp/calls && tail -1 /tmp/calls | grep -q "^systemctl reboot" &&
	grep -q "damaged records" "$TRIG" 2>/dev/null &&
	ok "the servers out of reach: the night's run still checks, and restarts for damaged records" ||
	bad "the servers out of reach: the night's run still checks, and restarts for damaged records" "$(cat /tmp/calls)"

vreset; echo 3 > /tmp/VERIFY_RC; printf 'bash\t/usr/bin/bash\tzeros\n' > /tmp/VERIFY_BAD
"$U" run now >/dev/null 2>&1
! grep -q "^verify" /tmp/calls && ! grep -q -- "--reinstall" /tmp/calls && ! grep -q "^systemctl reboot" /tmp/calls &&
	ok "Update now doesn't check, put right or restart" || bad "Update now doesn't check, put right or restart" "$(cat /tmp/calls)"

vreset; echo 3 > /tmp/VERIFY_RC; printf 'bash\t/usr/bin/bash\tzeros\n' > /tmp/VERIFY_BAD
mkdir -p /boot/settings; echo automatic=no > /boot/settings/updates.txt
"$U" run night >/dev/null 2>&1; rm -f /boot/settings/updates.txt
grep -q "^verify check$" /tmp/calls && ! grep -qE "apt-get|of-update-apt|systemctl reboot" /tmp/calls && [ ! -e "$TRIG" ] &&
	ok "automatic off: the night's run still checks, but installs and restarts nothing" ||
	bad "automatic off: the night's run still checks, but installs and restarts nothing" "$(cat /tmp/calls)"
PY=$'ii \tpython3-minimal=3.13.5-1\nii \tlibpython3.13-minimal=3.13.5-2'
vreset; printf '127\n0\n' > /tmp/VERIFY_RCS; echo "$PY" > /tmp/PYPKGS
"$U" run night >/dev/null 2>&1
grep -q "^apt-get install -y -q --reinstall python3-minimal=3.13.5-1 libpython3.13-minimal=3.13.5-2$" /tmp/calls &&
	[ "$(grep -c '^verify check$' /tmp/calls)" = 2 ] && ! grep -q "^systemctl reboot" /tmp/calls && [ ! -e "$TRIG" ] &&
	ok "the check can't run: Python goes in again, the check runs again, no restart" ||
	bad "the check can't run: Python goes in again, the check runs again, no restart" "$(cat /tmp/calls)"

vreset; echo 139 > /tmp/VERIFY_RC; echo "$PY" > /tmp/PYPKGS
mkdir -p /boot/settings; echo automatic=no > /boot/settings/updates.txt
"$U" run night >/dev/null 2>&1; rm -f /boot/settings/updates.txt
grep -q "^verify check$" /tmp/calls && ! grep -qE "apt-get|systemctl reboot" /tmp/calls && [ ! -e "$TRIG" ] &&
	ok "the check can't run, automatic off: nothing installed or restarted" ||
	bad "the check can't run, automatic off: nothing installed or restarted" "$(cat /tmp/calls)"

vreset; echo 3 > /tmp/VERIFY_RC; printf 'bash\t/usr/bin/bash\tzeros\n' > /tmp/VERIFY_BAD; echo "inode: 3 (1985 (checksum))" > /tmp/VERIFY_DETAIL
"$U" run night >/dev/null 2>&1
! grep -q -- "--reinstall" /tmp/calls && tail -1 /tmp/calls | grep -q "^systemctl reboot" &&
	[ "$(cat /tmp/verifydir/fsck-restart 2>/dev/null)" = "inode: 3 (1985 (checksum))" ] &&
	ok "damaged records and packages: the restart first, nothing installed onto the damage" ||
	bad "damaged records and packages: the restart first, nothing installed onto the damage" "$(cat /tmp/calls)"

vreset; echo 2 > /tmp/VERIFY_RC; echo "inode: 3 (1985 (checksum))" > /tmp/VERIFY_DETAIL
mkdir -p /tmp/verifydir; cp /tmp/VERIFY_DETAIL /tmp/verifydir/fsck-restart
"$U" run night >/dev/null 2>&1
! grep -q "^systemctl reboot" /tmp/calls && [ ! -e "$TRIG" ] &&
	ok "the same damaged records after a full check: no restart for them again" ||
	bad "the same damaged records after a full check: no restart for them again" "$(cat /tmp/calls)"

vreset; echo 2 > /tmp/VERIFY_RC; echo "block bitmap: 1 (group 7)" > /tmp/VERIFY_DETAIL; echo 1 > /tmp/MAXMOUNT
"$U" run night >/dev/null 2>&1
tail -1 /tmp/calls | grep -q "^systemctl reboot" && [ ! -e "$TRIG" ] &&
	ok "damaged records, the root checked in full at every start: a plain restart" ||
	bad "damaged records, the root checked in full at every start: a plain restart" "$(cat /tmp/calls)"

vreset; echo 1 > /tmp/VERIFY_RC; printf 'bash\t/usr/bin/bash\tchanged\n' > /tmp/VERIFY_BAD; touch /tmp/STILL_BAD
"$U" run night >/dev/null 2>&1
A=$(grep -c -- "--reinstall bash=" /tmp/calls); : > /tmp/calls
"$U" run night >/dev/null 2>&1
[ "$A" = 1 ] && ! grep -q -- "--reinstall bash=" /tmp/calls && grep -qx "bash=$BASHV" /tmp/verifydir/stuck &&
	ok "still damaged straight after going in again: not tried again at that version" ||
	bad "still damaged straight after going in again: not tried again at that version" "$A; $(cat /tmp/calls /tmp/verifydir/stuck)"

# Damage that keeps changing (a memory failing in new places): a restart for the full check twice,
# then, found again after the second, a reinstall asked for, not a restart every night for ever
vreset; echo 2 > /tmp/VERIFY_RC; echo 1 > /tmp/VERIFY_INODES
R=""
for D in "inode: 1 (100 (checksum))" "inode: 1 (200 (checksum))" "inode: 1 (300 (checksum))"; do
	echo "$D" > /tmp/VERIFY_DETAIL; : > /tmp/calls
	"$U" run night >/dev/null 2>&1
	R+="$(tail -1 /tmp/calls | grep -q '^systemctl reboot' && echo restart || echo stay)$([ -e /tmp/verifydir/recovery ] && echo +reinstall) "
	newboot
done
[ "$R" = "restart restart stay+reinstall " ] && grep -q "after 2 full checks" /tmp/verifydir/recovery 2>/dev/null &&
	ok "damage found again after two full checks: a reinstall asked for, not a third restart" ||
	bad "damage found again after two full checks: a reinstall asked for, not a third restart" "$R; $(cat /tmp/verifydir/recovery 2>/dev/null)"
# a run that didn't restart (the same start) doesn't count as a full check
vreset; echo 2 > /tmp/VERIFY_RC; echo 1 > /tmp/VERIFY_INODES; echo "inode: 1 (100 (checksum))" > /tmp/VERIFY_DETAIL
"$U" run night >/dev/null 2>&1; echo "inode: 1 (200 (checksum))" > /tmp/VERIFY_DETAIL; : > /tmp/calls
"$U" run night >/dev/null 2>&1
[ "$(cat /tmp/verifydir/fsck-restarts 2>/dev/null)" = 1 ] && tail -1 /tmp/calls | grep -q '^systemctl reboot' && [ ! -e /tmp/verifydir/recovery ] &&
	ok "  noted twice in one start: counted once" || bad "  noted twice in one start: counted once" "$(cat /tmp/verifydir/fsck-restarts 2>/dev/null); $(cat /tmp/calls)"
# all well again: the count goes
rm -f /tmp/VERIFY_DETAIL /tmp/VERIFY_INODES; echo 0 > /tmp/VERIFY_RC; newboot
"$U" run night >/dev/null 2>&1
[ ! -e /tmp/verifydir/fsck-restarts ] && [ ! -e /tmp/verifydir/fsck-restart ] &&
	ok "  all well again: the count and the note go" || bad "  all well again: the count and the note go" "$(ls /tmp/verifydir)"

# A unit switched off at night (its catch-up): damage noted, no restart; the next time it's switched
# on (the full check), the same damage still there: a reinstall asked for
vreset; echo 2 > /tmp/VERIFY_RC; echo 1 > /tmp/VERIFY_INODES; echo "inode: 1 (5120 (checksum))" > /tmp/VERIFY_DETAIL
sed -i "s/^last=.*/last=$(( $(date +%s) - 25 * 3600 ))/" "$STATUS"
"$U" run catchup >/dev/null 2>&1
! grep -q "^systemctl reboot" /tmp/calls && [ "$(cat /tmp/verifydir/fsck-restart 2>/dev/null)" = "inode: 1 (5120 (checksum))" ] && [ ! -e "$TRIG" ] && [ ! -e /tmp/verifydir/recovery ] &&
	ok "the catch-up: damage noted for the full check at the next start, no restart" ||
	bad "the catch-up: damage noted for the full check at the next start, no restart" "$(cat /tmp/calls; ls /tmp/verifydir)"
# the same start again (a night run before it's been switched off): not yet a full check
: > /tmp/calls; "$U" run night >/dev/null 2>&1
tail -1 /tmp/calls | grep -q "^systemctl reboot" && [ ! -e /tmp/verifydir/recovery ] &&
	ok "  the same start's night run: a restart for the full check, not a reinstall" ||
	bad "  the same start's night run: a restart for the full check, not a reinstall" "$(cat /tmp/calls /tmp/verifydir/recovery 2>/dev/null)"
vreset; echo 2 > /tmp/VERIFY_RC; echo 1 > /tmp/VERIFY_INODES; echo "inode: 1 (5120 (checksum))" > /tmp/VERIFY_DETAIL
sed -i "s/^last=.*/last=$(( $(date +%s) - 25 * 3600 ))/" "$STATUS"
"$U" run catchup >/dev/null 2>&1; newboot; : > /tmp/calls
sed -i "s/^last=.*/last=$(( $(date +%s) - 25 * 3600 ))/" "$STATUS"
"$U" run catchup >/dev/null 2>&1
! grep -q "^systemctl reboot" /tmp/calls && grep -q "still there after a full check" /tmp/verifydir/recovery 2>/dev/null &&
	ok "  switched on again, the same damage after its full check: a reinstall asked for" ||
	bad "  switched on again, the same damage after its full check: a reinstall asked for" "$(cat /tmp/calls /tmp/verifydir/recovery 2>/dev/null)"

# Damage past mending (judge_damage): no restart, nothing installed, the owner asked to reinstall
vreset; echo 3 > /tmp/VERIFY_RC; printf 'bash\t/usr/bin/bash\tzeros\n' > /tmp/VERIFY_BAD; echo "inode: 3 (1985 (checksum))" > /tmp/VERIFY_DETAIL; echo 3 > /tmp/VERIFY_INODES; echo 1 > /tmp/VERIFY_CINODES
"$U" run night >/dev/null 2>&1
! grep -qE -- "--reinstall|^systemctl reboot" /tmp/calls && [ ! -e "$TRIG" ] && [ ! -e /tmp/verifydir/fsck-restart ] &&
	grep -qx "why=records" /tmp/verifydir/recovery 2>/dev/null && [ "$(field state)" = idle ] && [ "$(grep -c '^ping recover$' /tmp/calls)" = 1 ] &&
	ok "damaged inodes the system needs: no restart, nothing installed, a reinstall asked for, and BirdsLikeWires told at once" ||
	bad "damaged inodes the system needs: no restart, nothing installed, a reinstall asked for" "$(cat /tmp/calls /tmp/verifydir/recovery)"
: > /tmp/calls
"$U" run night >/dev/null 2>&1
grep -q "^verify check$" /tmp/calls && ! grep -qE "of-update-apt upgrade|apt-get|^systemctl reboot|^ping" /tmp/calls &&
	[ -e /tmp/verifydir/recovery ] &&
	ok "to be reinstalled: the next night's run only checks (and tells nobody again)" ||
	bad "to be reinstalled: the next night's run only checks" "$(cat /tmp/calls)"
rm -f /tmp/VERIFY_DETAIL /tmp/VERIFY_INODES /tmp/VERIFY_CINODES /tmp/VERIFY_BAD; echo 0 > /tmp/VERIFY_RC; : > /tmp/calls
"$U" run night >/dev/null 2>&1
[ ! -e /tmp/verifydir/recovery ] && ! grep -q "of-update-apt upgrade" /tmp/calls &&
	ok "to be reinstalled, then nothing damaged: the request's taken back" ||
	bad "to be reinstalled, then nothing damaged: the request's taken back" "$(cat /tmp/calls)"

vreset; echo 1 > /tmp/VERIFY_RC; printf 'bash\t/usr/bin/bash\tchanged\n' > /tmp/VERIFY_BAD; echo bash > /tmp/VERIFY_CRIT; touch /tmp/STILL_BAD
"$U" run night >/dev/null 2>&1
grep -q -- "--reinstall bash=" /tmp/calls && ! grep -q "^systemctl reboot" /tmp/calls &&
	grep -qx "why=files" /tmp/verifydir/recovery 2>/dev/null && grep -qx "detail=bash" /tmp/verifydir/recovery &&
	ok "a package needed to start, still damaged once installed again: a reinstall asked for, no restart" ||
	bad "a package needed to start, still damaged once installed again: a reinstall asked for, no restart" "$(cat /tmp/calls /tmp/verifydir/recovery)"

vreset; echo 1 > /tmp/VERIFY_RC; printf 'bash\t/usr/bin/bash\tchanged\n' > /tmp/VERIFY_BAD; echo bash > /tmp/VERIFY_CRIT
"$U" run night >/dev/null 2>&1
grep -q -- "--reinstall bash=" /tmp/calls && [ ! -e /tmp/verifydir/recovery ] &&
	ok "a package needed to start, mended by installing it again: no reinstall asked for" ||
	bad "a package needed to start, mended by installing it again: no reinstall asked for" "$(cat /tmp/calls /tmp/verifydir/recovery)"

# Other damaged inodes: the full check as it next starts; if they're still there after it, a reinstall
vreset; echo 2 > /tmp/VERIFY_RC; echo "inode: 1 (5120 (checksum))" > /tmp/VERIFY_DETAIL; echo 1 > /tmp/VERIFY_INODES
"$U" run night >/dev/null 2>&1
tail -1 /tmp/calls | grep -q "^systemctl reboot" && [ "$(cat /tmp/verifydir/fsck-restart 2>/dev/null)" = "inode: 1 (5120 (checksum))" ] &&
	[ ! -e /tmp/verifydir/recovery ] &&
	ok "a damaged inode the system doesn't need: a restart into the full check" ||
	bad "a damaged inode the system doesn't need: a restart into the full check" "$(cat /tmp/calls /tmp/verifydir/recovery 2>/dev/null)"
: > /tmp/calls; newboot
"$U" run night >/dev/null 2>&1
! grep -q "^systemctl reboot" /tmp/calls && grep -qx "why=records" /tmp/verifydir/recovery 2>/dev/null && grep -q "still there after a full check" /tmp/verifydir/recovery &&
	ok "the same damaged inode after the full check: a reinstall asked for" ||
	bad "the same damaged inode after the full check: a reinstall asked for" "$(cat /tmp/calls /tmp/verifydir/recovery 2>/dev/null)"

vreset; echo 2 > /tmp/VERIFY_RC; echo "descriptor: 1 (group 3)" > /tmp/VERIFY_DETAIL; echo 1 > /tmp/VERIFY_UNKNOWN
"$U" run night >/dev/null 2>&1
! grep -q "^systemctl reboot" /tmp/calls && grep -qx "why=records" /tmp/verifydir/recovery 2>/dev/null &&
	ok "a group whose inodes can't be looked at: a reinstall asked for" ||
	bad "a group whose inodes can't be looked at: a reinstall asked for" "$(cat /tmp/calls /tmp/verifydir/recovery 2>/dev/null)"

vreset; echo 3 > /tmp/VERIFY_RC; printf 'libc6\t/usr/lib/libc.so.6\tzeros\n' > /tmp/VERIFY_BAD; echo libc6 > /tmp/VERIFY_CRIT; echo "block bitmap: 1 (group 7)" > /tmp/VERIFY_DETAIL
"$U" run night >/dev/null 2>&1
! grep -qE -- "--reinstall|^systemctl reboot" /tmp/calls && grep -qx "why=files" /tmp/verifydir/recovery 2>/dev/null &&
	ok "damaged records and a package needed to start: a reinstall asked for, no restart" ||
	bad "damaged records and a package needed to start: a reinstall asked for, no restart" "$(cat /tmp/calls /tmp/verifydir/recovery 2>/dev/null)"

vreset; echo 1 > /tmp/VERIFY_RC; printf 'bash\t/usr/bin/bash\tchanged\n' > /tmp/VERIFY_BAD; echo bash > /tmp/VERIFY_CRIT; touch /tmp/STILL_BAD /tmp/REINSTALL_FAIL /run/reboot-required
"$U" run night >/dev/null 2>&1
grep -q -- "--reinstall bash=" /tmp/calls && ! grep -q "^systemctl reboot" /tmp/calls && [ ! -e /tmp/verifydir/recovery ] &&
	! grep -q bash /tmp/verifydir/stuck 2>/dev/null &&
	ok "a package needed to start that couldn't be fetched: tried again next time, no reinstall asked for, no restart" ||
	bad "a package needed to start that couldn't be fetched: tried again next time, no reinstall asked for, no restart" "$(cat /tmp/calls /tmp/verifydir/recovery /tmp/verifydir/stuck 2>/dev/null)"

vreset; printf 'checked=1\nmetadata=ok\nmetadata_inodes=0\nbad_packages=\ncritical=\n' > /tmp/verifydir/status 2>/dev/null || { mkdir -p /tmp/verifydir; printf 'checked=1\nmetadata=ok\nmetadata_inodes=0\nbad_packages=\ncritical=\n' > /tmp/verifydir/status; }
echo 6 > /tmp/VERIFY_RC; touch /tmp/VERIFY_STALE; mkdir -p /tmp/verifydir/recovery.new
"$U" run night >/dev/null 2>&1
! grep -q "^systemctl reboot" /tmp/calls && [ ! -e /tmp/verifydir/recovery ] && grep -qx "why=records" /tmp/runverify/recovery 2>/dev/null &&
	ok "damaged records, the results not kept (a read-only root): a reinstall asked for, in /run, no restart" ||
	bad "damaged records, the results not kept (a read-only root): a reinstall asked for, in /run, no restart" "$(cat /tmp/calls /tmp/runverify/recovery 2>/dev/null)"
: > /tmp/calls
"$U" run now >/dev/null 2>&1
! grep -qE "verify|of-update-apt|apt-get" /tmp/calls &&
	ok "to be reinstalled: Update now does nothing" || bad "to be reinstalled: Update now does nothing" "$(cat /tmp/calls)"

# The root read-only as the check ends (the kernel found damage), its results in /run: one damaged
# inode the system doesn't need, so a restart for the full check, even from a catch-up; no reinstall
vreset; echo 3 > /tmp/VERIFY_RC; printf 'bc\t/usr/bin/bc\tunreadable\n' > /tmp/VERIFY_BAD; echo "inode: 1 (1985 (checksum))" > /tmp/VERIFY_DETAIL; echo 1 > /tmp/VERIFY_INODES; touch /tmp/VERIFY_TORUN
sed -i "s/^last=.*/last=$(( $(date +%s) - 25 * 3600 ))/" "$STATUS"   # (a night missed: the catch-up runs)
"$U" run catchup >/dev/null 2>&1
tail -1 /tmp/calls | grep -q "^systemctl reboot" && ! grep -q -- "--reinstall" /tmp/calls && [ ! -e /tmp/verifydir/recovery ] && [ ! -e /tmp/runverify/recovery ] &&
	ok "a read-only root, results in /run, nothing the system needs damaged: restarts for the full check, even from a catch-up" ||
	bad "a read-only root, results in /run, nothing the system needs damaged: restarts for the full check, even from a catch-up" "$(cat /tmp/calls /tmp/runverify/recovery 2>/dev/null)"
# and with one the system needs: a reinstall asked for, in /run, no restart
vreset; echo 3 > /tmp/VERIFY_RC; printf 'bash\t/usr/bin/bash\tunreadable\n' > /tmp/VERIFY_BAD; echo bash > /tmp/VERIFY_CRIT; echo "inode: 1 (1985 (checksum))" > /tmp/VERIFY_DETAIL; echo 1 > /tmp/VERIFY_INODES; echo 1 > /tmp/VERIFY_CINODES; touch /tmp/VERIFY_TORUN
mkdir -p /tmp/verifydir/recovery.new
"$U" run night >/dev/null 2>&1
! grep -q "^systemctl reboot" /tmp/calls && grep -qx "why=records" /tmp/runverify/recovery 2>/dev/null &&
	ok "  one the system needs: a reinstall asked for, no restart" ||
	bad "  one the system needs: a reinstall asked for, no restart" "$(cat /tmp/calls /tmp/runverify/recovery 2>/dev/null)"

vreset; echo 3 > /tmp/VERIFY_RC; printf 'bash\t/usr/bin/bash\tzeros\n' > /tmp/VERIFY_BAD; echo "inode: 3 (1985 (checksum))" > /tmp/VERIFY_DETAIL; echo 3 > /tmp/VERIFY_INODES; echo 1 > /tmp/VERIFY_CINODES
touch /tmp/PING_OFF; "$U" run night >/dev/null 2>&1; rm -f /tmp/PING_OFF /tmp/VERIFY_DETAIL /tmp/VERIFY_INODES /tmp/VERIFY_CINODES /tmp/VERIFY_BAD
grep -qx "why=records" /tmp/verifydir/recovery 2>/dev/null && ! grep -q "^ping" /tmp/calls &&
	ok "a reinstall asked for with the messages turned off: nothing sent" ||
	bad "a reinstall asked for with the messages turned off: nothing sent" "$(cat /tmp/calls)"

vreset; mkdir -p /tmp/verifydir; printf 'why=records\ndetail=x\nsince=1\n' > /tmp/verifydir/recovery
echo 1 > /tmp/VERIFY_RC; printf 'bc\t/usr/bin/bc\tmissing\n' > /tmp/VERIFY_BAD
"$U" run night >/dev/null 2>&1
[ ! -e /tmp/verifydir/recovery ] && ! grep -q -- "--reinstall" /tmp/calls &&
	ok "to be reinstalled, the inodes mended (a full check) but a package left damaged: taken back, mended next time" ||
	bad "to be reinstalled, the inodes mended (a full check) but a package left damaged: taken back, mended next time" "$(cat /tmp/calls /tmp/verifydir/recovery 2>/dev/null)"

vreset; echo 1 > /tmp/VERIFY_RC; printf 'bash\t/usr/bin/bash\tchanged\n' > /tmp/VERIFY_BAD; echo bash > /tmp/VERIFY_CRIT
mkdir -p /boot/settings; echo automatic=no > /boot/settings/updates.txt
"$U" run night >/dev/null 2>&1; rm -f /boot/settings/updates.txt
[ ! -e /tmp/verifydir/recovery ] && ! grep -qE "apt-get|systemctl reboot" /tmp/calls &&
	ok "automatic off, a package needed to start damaged: not past mending (nothing's been tried)" ||
	bad "automatic off, a package needed to start damaged: not past mending (nothing's been tried)" "$(cat /tmp/calls /tmp/verifydir/recovery)"

vreset; echo 0 > /tmp/PENDING; touch /tmp/SLOW
"$U" run night >/dev/null 2>&1 & P=$!
sleep 1; kill -TERM $P; wait $P; rc=$?
[ $rc = 143 ] && ! grep -q "^verify" /tmp/calls && [ "$(field state)" = idle ] &&
	ok "stopped during the night's run: out, with no check" ||
	bad "stopped during the night's run: out, with no check (rc $rc)" "$(cat /tmp/calls)"
vreset; unset OF_UPDATE_VERIFY OF_UPDATE_VERIFYDIR OF_UPDATE_EXT4SYS

# The owner's time: updates.txt sets the night timer (a drop-in, none for the default).
reset
mkdir -p /boot/settings /usr/lib/openframe/settings
cp /src/overlay-debian-trixie/boot/settings/updates.txt /usr/lib/openframe/settings/
printf '#!/bin/sh\nexit 0\n' > /usr/lib/openframe/bootrw; chmod 755 /usr/lib/openframe/bootrw
DROP=/etc/systemd/system/of-update-night.timer.d/time.conf
"$U" schedule >/dev/null 2>&1
[ ! -e "$DROP" ] && [ "$(field time)" = 03:00 ] && ok "no updates.txt: 03:00, no drop-in" || bad "no updates.txt: 03:00, no drop-in" "$(cat "$DROP" 2>&1)"
for v in "time=11" "time = 11:00" "TIME=11:00\r"; do
	printf "$v\n" > /boot/settings/updates.txt
	[ "$(field time)" = 11:00 ] || bad "'$v' reads as 11:00" "$(field time)"
done
ok "the time reads however it's written"
printf 'time=25:00\n' > /boot/settings/updates.txt
[ "$(field time)" = 03:00 ] && ok "a time that isn't one: 03:00" || bad "a time that isn't one: 03:00" "$(field time)"
: > /tmp/calls
"$U" set-time 11:00 >/dev/null 2>&1
grep -qx "time=11:00" /boot/settings/updates.txt && grep -qx "OnCalendar=\*-\*-\* 11:00:00" "$DROP" &&
	grep -q "try-restart of-update-night.timer" /tmp/calls && ok "set-time writes updates.txt and moves the timer" ||
	bad "set-time writes updates.txt and moves the timer" "$(cat /boot/settings/updates.txt "$DROP" /tmp/calls)"
: > /tmp/calls
"$U" schedule >/dev/null 2>&1
[ ! -s /tmp/calls ] && ok "unchanged: the timer's left alone" || bad "unchanged: the timer's left alone" "$(cat /tmp/calls)"
rm /boot/settings/updates.txt
"$U" set-time 15:00 >/dev/null 2>&1
grep -qx "time=15:00" /boot/settings/updates.txt && grep -q "^## Updates" /boot/settings/updates.txt &&
	ok "with no updates.txt, set-time writes the template's" || bad "with no updates.txt, set-time writes the template's" "$(cat /boot/settings/updates.txt)"
"$U" set-time 03:00 >/dev/null 2>&1
[ ! -e "$DROP" ] && ok "back to 03:00: the drop-in goes" || bad "back to 03:00: the drop-in goes"
"$U" set-time 3pm >/dev/null 2>&1 && bad "set-time refuses what isn't a time" || ok "set-time refuses what isn't a time"

# Automatic updates off (updates.txt's automatic=no): the night's run and the catch-up look for nothing, and restart for nothing; asked for, it all still works.
reset
printf 'time=03:00\nautomatic=no\n' > /boot/settings/updates.txt
echo 1 > /tmp/PENDING; touch /run/reboot-required
"$U" run night >/dev/null 2>&1
! grep -qE "of-update-apt|apt-get|systemctl reboot" /tmp/calls && ok "automatic off: the night's run looks for nothing, and doesn't restart" ||
	bad "automatic off: the night's run looks for nothing, and doesn't restart" "$(cat /tmp/calls)"
"$U" run catchup >/dev/null 2>&1
! grep -qE "of-update-apt|apt-get" /tmp/calls && ok "automatic off: nor does the catch-up" || bad "automatic off: nor does the catch-up" "$(cat /tmp/calls)"
[ "$(field automatic)" = no ] && ok "status says automatic=no" || bad "status says automatic=no" "$("$U" status)"
"$U" run now >/dev/null 2>&1
grep -q "^of-update-apt upgrade" /tmp/calls && ok "automatic off: Update now still updates" || bad "automatic off: Update now still updates" "$(cat /tmp/calls)"
: > /tmp/calls; "$U" check >/dev/null 2>&1
grep -q "^of-update-apt" /tmp/calls && ok "automatic off: Check now still looks" || bad "automatic off: Check now still looks" "$(cat /tmp/calls)"
for v in "AUTOMATIC = Off" 'automatic="no"' "automatic=false\r"; do
	printf "time=03:00\n$v\n" > /boot/settings/updates.txt
	[ "$(field automatic)" = no ] || bad "'$v' reads as off" "$(field automatic)"
done
ok "off reads however it's written"
printf 'time=11:00\n Automatic = no\n# a note\n' > /boot/settings/updates.txt
"$U" set-auto yes >/dev/null 2>&1
[ "$(field automatic)" = yes ] && grep -qx "automatic=yes" /boot/settings/updates.txt && grep -qx "time=11:00" /boot/settings/updates.txt && grep -qx "# a note" /boot/settings/updates.txt &&
	[ "$(grep -ci automatic /boot/settings/updates.txt)" = 1 ] && ok "set-auto yes rewrites the line, keeping the rest" || bad "set-auto yes rewrites the line, keeping the rest" "$(cat /boot/settings/updates.txt)"
reset; echo 11:05 > /tmp/CLOCK; "$U" run night >/dev/null 2>&1; rm -f /tmp/CLOCK
grep -q "^of-update-apt upgrade" /tmp/calls && ok "automatic on again: the night's run updates" || bad "automatic on again: the night's run updates" "$(cat /tmp/calls)"
printf 'time=11:00\n' > /boot/settings/updates.txt
"$U" set-auto no >/dev/null 2>&1
grep -qx "automatic=no" /boot/settings/updates.txt && grep -qx "time=11:00" /boot/settings/updates.txt && ok "set-auto adds the line when there's none" || bad "set-auto adds the line when there's none" "$(cat /boot/settings/updates.txt)"
printf 'time=11:00' > /boot/settings/updates.txt
"$U" set-auto no >/dev/null 2>&1
grep -qx "automatic=no" /boot/settings/updates.txt && grep -qx "time=11:00" /boot/settings/updates.txt && [ "$(field automatic)" = no ] && [ "$(field time)" = 11:00 ] &&
	ok "set-auto adds its line after a last line with no newline" || bad "set-auto adds its line after a last line with no newline" "$(cat /boot/settings/updates.txt)"
printf '#!/bin/sh\n[ "$1" = open ] && exit 1\nexit 0\n' > /usr/lib/openframe/bootrw
printf 'time=11:00\nautomatic=no\n' > /boot/settings/updates.txt
"$U" set-auto yes >/dev/null 2>&1 && bad "set-auto says so when OF-BOOT can't be opened" || ok "set-auto says so when OF-BOOT can't be opened"
grep -qx "automatic=no" /boot/settings/updates.txt && ok "and leaves the file as it was" || bad "and leaves the file as it was" "$(cat /boot/settings/updates.txt)"
printf '#!/bin/sh\nexit 0\n' > /usr/lib/openframe/bootrw
rm /boot/settings/updates.txt
"$U" set-auto no >/dev/null 2>&1
grep -qx "automatic=no" /boot/settings/updates.txt && grep -qx "time=03:00" /boot/settings/updates.txt && grep -q "^## Updates" /boot/settings/updates.txt &&
	ok "with no updates.txt, set-auto writes the template's" || bad "with no updates.txt, set-auto writes the template's" "$(cat /boot/settings/updates.txt)"
"$U" set-auto maybe >/dev/null 2>&1 && bad "set-auto refuses anything but yes or no" || ok "set-auto refuses anything but yes or no"
rm -f /boot/settings/updates.txt

# What's held back counts as waiting, so Check now says so (and Update now says why).
reset
echo 2 > /tmp/PENDING; echo pkg2 > /tmp/UU_KEEP; echo openframe-scripts > /tmp/KEPT_REMOVES
"$U" check >/dev/null 2>&1
[ "$(field pending)" = 2 ] && [ "$("$U" status | grep -c '^item=')" = 1 ] &&
	ok "a held-back update counts as waiting, though it isn't listed" || bad "a held-back update counts as waiting" "$("$U" status)"
rm -f /tmp/UU_KEEP /tmp/KEPT_REMOVES

# How it's going: the lists' percent from apt's own count, and of-update-apt's percent, bytes and package, passed on while a run holds the lock.
reset
"$U" check >/dev/null 2>&1
grep -qx "state=checking" /tmp/state-seen && grep -qx "percent=42" /tmp/state-seen && grep -qx "kind=check" /tmp/state-seen &&
	ok "checking shows apt's percent, as a check" || bad "checking shows apt's percent, as a check" "$(cat /tmp/state-seen)"
echo 1 > /tmp/PENDING; "$U" check >/dev/null 2>&1
( flock 8; sleep 3 ) 8>/run/of-update.lock &
sleep 0.3
printf 'state=downloading\nsince=1\nkind=update\npercent=40\ngot=400\nsize=1000\n' > /run/of-update/state
st=$("$U" status)
grep -qx "percent=40" <<< "$st" && grep -qx "got=400" <<< "$st" && grep -qx "size=1000" <<< "$st" && grep -qx "kind=update" <<< "$st" &&
	ok "downloading: of-update-apt's percent and bytes" || bad "downloading: of-update-apt's percent and bytes" "$st"
printf 'state=installing\nsince=1\nkind=update\npercent=73\nnow=pkg1\n' > /run/of-update/state
st=$("$U" status)
grep -qx "percent=73" <<< "$st" && grep -qx "now=pkg1" <<< "$st" && ok "installing: apt's percent and the package going in" || bad "installing: apt's percent and the package going in" "$st"
wait

# A state left by a run that was killed doesn't stick.
printf 'state=installing\nsince=1\n' > /run/of-update/state
[ "$(field state)" = idle ] && ok "a stale state reads as idle" || bad "a stale state reads as idle" "$("$U" status)"

echo
[ "$FAILS" -eq 0 ] && echo "all passed" || echo "$FAILS failed"
exit "$FAILS"
