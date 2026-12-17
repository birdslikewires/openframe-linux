#!/bin/bash
# Focused tests for the standalone OpenFrame Spotify Soloist package.

set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
bad() { echo "spotify-soloist: $*" >&2; exit 1; }

for script in \
	"$root/spotify-soloist/soloist-qemu" \
	"$root/spotify-soloist/soloist-acquire" \
	"$root/spotify-soloist/soloist-preferences" \
	"$root/spotify-soloist/spotify-soloist-service" \
	"$root/spotify-soloist/of-spotify-soloist" \
	"$root/spotify-soloist/build.sh" \
	"$root/spotify-soloist/postinst" "$root/spotify-soloist/prerm" \
	"$root/spotify-soloist/postrm"; do
	bash -n "$script"
done

operator_control=$work/of-spotify-soloist
sed \
	-e "s#^API=/etc/openframe-spotify-soloist/api-key#API=$work/operator-key#" \
	-e "s#^CONFIG=/etc/openframe-spotify-soloist/service.env#CONFIG=$work/service.env#" \
	"$root/spotify-soloist/of-spotify-soloist" > "$operator_control"
chmod 0755 "$operator_control"
printf 'diagnostic-fixture\r\n' > "$work/operator-key"
key_info=$("$operator_control" key-info)
[ "$key_info" = \
	"API key: 18 bytes, SHA-256 prefix $(printf 'diagnostic-fixture' | sha256sum | cut -c1-12)" ] ||
	bad "key-info did not report the normalized byte length and digest"
! grep -q 'diagnostic-fixture' <<< "$key_info" ||
	bad "key-info disclosed the credential"
printf 'bad\000key\n' > "$work/operator-key"
if "$operator_control" key-info >"$work/key-info.out" 2>&1; then
	bad "key-info accepted an embedded NUL"
fi
grep -q 'NUL or embedded line break' "$work/key-info.out" ||
	bad "key-info did not explain the invalid credential"
mkdir -p "$work/operator-bin"
cat > "$work/operator-bin/id" <<'ID'
#!/bin/sh
echo 0
ID
cat > "$work/operator-bin/chown" <<'CHOWN'
#!/bin/sh
exit 0
CHOWN
cat > "$work/operator-bin/systemctl" <<'SYSTEMCTL'
#!/bin/sh
exit 0
SYSTEMCTL
chmod 0755 "$work/operator-bin/"*
PATH="$work/operator-bin:$PATH" "$operator_control" set-verbose on
[ "$(cat "$work/service.env")" = $'OF_SOLOIST_VERBOSE=1\nOF_SOLOIST_QUALITY=low' ] ||
	bad "set-verbose did not persist the supported verbose setting"
[ "$(stat -c %a "$work/service.env")" = 600 ] ||
	bad "set-verbose did not protect its environment file"
PATH="$work/operator-bin:$PATH" "$operator_control" set-quality normal
[ "$(cat "$work/service.env")" = $'OF_SOLOIST_VERBOSE=1\nOF_SOLOIST_QUALITY=normal' ] ||
	bad "set-quality did not preserve verbose configuration"

preferences=$work/preferences-data
mkdir -p "$preferences/settings/Users/user-name"
printf 'unrelated=value\naudio.play_bitrate_enumeration=9\n' \
	> "$preferences/settings/prefs"
printf 'audio.allow_downgrade=false\nuser=value\n' \
	> "$preferences/settings/Users/user-name/prefs"
"$root/spotify-soloist/soloist-preferences" "$preferences" low
grep -qx 'unrelated=value' "$preferences/settings/prefs" &&
	grep -qx 'audio.play_bitrate_enumeration=1' "$preferences/settings/prefs" &&
	grep -qx 'audio.play_bitrate_non_metered_enumeration=1' \
		"$preferences/settings/prefs" &&
	grep -qx 'audio.allow_downgrade=true' "$preferences/settings/prefs" &&
	grep -qx 'user=value' "$preferences/settings/Users/user-name/prefs" &&
	grep -qx 'audio.sync_bitrate_enumeration=1' \
		"$preferences/settings/Users/user-name/prefs" ||
	bad "startup preferences did not safely cap Soloist bitrate"
[ "$(stat -c %a "$preferences/settings/prefs")" = 600 ] ||
	bad "startup preferences were not protected"
if "$root/spotify-soloist/soloist-preferences" "$preferences" extreme; then
	bad "startup preferences accepted an unknown quality"
fi
export OF_SOLOIST_PREFERENCES="$root/spotify-soloist/soloist-preferences"

# ARM32 wrapper: exact guest loader, pinned shim preload, ALSA default and argv.
runtime=$work/armhf
archlib=$runtime/usr/lib/arm-linux-gnueabihf
loader=$runtime/lib/ld-linux-armhf.so.3
mkdir -p "$archlib" "${loader%/*}"
: > "$loader"
chmod 0755 "$loader"
armelf() {
	dd if=/dev/zero of="$1" bs=1 count=40 status=none
	printf '\177ELF\001\001\001\000' |
		dd of="$1" bs=1 seek=0 conv=notrunc status=none
	printf '\050\000' |
		dd of="$1" bs=1 seek=18 conv=notrunc status=none
	printf '\000\004\000\005' |
		dd of="$1" bs=1 seek=36 conv=notrunc status=none
	chmod 0755 "$1"
}
armelf "$work/soloist"
armelf "$work/libpulse.so.0"
armelf "$work/libsoloist-credential.so.0"
cat > "$work/qemu" <<'QEMU'
#!/bin/sh
printf 'LD_PRELOAD=%s\nLD_LIBRARY_PATH=%s\nAPULSE_PLAYBACK_DEVICE=%s\nAPI_KEY=%s\nOF_SOLOIST_CREDENTIAL=%s\n' \
	"${LD_PRELOAD-unset}" "${LD_LIBRARY_PATH-unset}" \
	"${APULSE_PLAYBACK_DEVICE-unset}" "${API_KEY-unset}" \
	"${OF_SOLOIST_CREDENTIAL-unset}" > "$OF_SOLOIST_QEMU_ENV"
: > "$OF_SOLOIST_QEMU_ARGS"
for arg; do
	printf '%s\n' "$arg" >> "$OF_SOLOIST_QEMU_ARGS"
	case "$arg" in
		*/soloist-launcher)
			echo "simulated host kernel rejected guest execve of ARM launcher" >&2
			exit 126
			;;
	esac
done
QEMU
chmod 0755 "$work/qemu"
OF_SOLOIST_HOST_ARCH=i386 \
	OF_SOLOIST_QEMU_BIN="$work/qemu" \
	OF_SOLOIST_SYSROOT="$runtime" \
	OF_SOLOIST_SHIM="$work/libpulse.so.0" \
	OF_SOLOIST_CREDENTIAL_SHIM="$work/libsoloist-credential.so.0" \
	OF_SOLOIST_CREDENTIAL=/run/credentials/openframe-spotify-soloist.service/soloist-api-key \
	OF_SOLOIST_LOGIN_STATE=/run/openframe-spotify-soloist/login-state \
	OF_SOLOIST_AUDIO_SOCKET=/run/openframe-spotify-soloist/audio.sock \
	OF_SOLOIST_BINARY="$work/soloist" \
	OF_SOLOIST_QEMU_ENV="$work/qemu.env" \
	OF_SOLOIST_QEMU_ARGS="$work/qemu.args" \
	LD_PRELOAD=/host/secret.so LD_LIBRARY_PATH=/host/secret \
	"$root/spotify-soloist/soloist-qemu" \
		--device-name 'Open Frame' --data-dir '/state/a space' --ws 127.0.0.1:9878

grep -qx 'LD_PRELOAD=unset' "$work/qemu.env" &&
	grep -qx 'LD_LIBRARY_PATH=unset' "$work/qemu.env" &&
grep -qx 'API_KEY=unset' "$work/qemu.env" &&
	grep -qx 'OF_SOLOIST_CREDENTIAL=unset' "$work/qemu.env" &&
	grep -qx 'APULSE_PLAYBACK_DEVICE=default' "$work/qemu.env" ||
	bad "wrapper environment did not isolate the guest loader and select ALSA default"
grep -qx -- '-L' "$work/qemu.args" &&
	grep -qx "$runtime" "$work/qemu.args" &&
grep -qx "$loader" "$work/qemu.args" &&
	grep -qx -- '-E' "$work/qemu.args" &&
	grep -qx "LD_PRELOAD=$work/libsoloist-credential.so.0:$work/libpulse.so.0" "$work/qemu.args" &&
grep -qx "LD_LIBRARY_PATH=$work:$archlib" "$work/qemu.args" &&
	grep -qx "$work/soloist" "$work/qemu.args" &&
	grep -qx 'OF_SOLOIST_CREDENTIAL=/run/credentials/openframe-spotify-soloist.service/soloist-api-key' "$work/qemu.args" &&
grep -qx 'OF_SOLOIST_LOGIN_STATE=/run/openframe-spotify-soloist/login-state' "$work/qemu.args" &&
	grep -qx 'OF_SOLOIST_AUDIO_SOCKET=/run/openframe-spotify-soloist/audio.sock' "$work/qemu.args" &&
	! grep -q -- '--api-key' "$work/qemu.args" &&
	! grep -q 'direct-qemu-key' "$work/qemu.args" &&
	! grep -q 'soloist-launcher' "$work/qemu.args" ||
	bad "wrapper did not set the explicit ARM loader/shim preload"
grep -qx 'Open Frame' "$work/qemu.args" && grep -qx '/state/a space' "$work/qemu.args" ||
	bad "wrapper did not preserve Soloist arguments"
if OF_SOLOIST_HOST_ARCH=i386 OF_SOLOIST_QEMU_BIN="$work/qemu" \
	OF_SOLOIST_SYSROOT="$runtime" OF_SOLOIST_SHIM="$work/libpulse.so.0" \
	OF_SOLOIST_CREDENTIAL_SHIM="$work/libsoloist-credential.so.0" \
	OF_SOLOIST_CREDENTIAL=/run/credentials/openframe-spotify-soloist.service/soloist-api-key \
	OF_SOLOIST_BINARY="$work/soloist" \
	"$root/spotify-soloist/soloist-qemu" --api-key host-visible-key >/dev/null 2>&1; then
	bad "wrapper accepted a caller-supplied API key"
fi

cp "$work/soloist" "$work/not-arm"
printf '\003\000' | dd of="$work/not-arm" bs=1 seek=18 conv=notrunc status=none
if OF_SOLOIST_HOST_ARCH=i386 OF_SOLOIST_QEMU_BIN="$work/qemu" \
	OF_SOLOIST_SYSROOT="$runtime" OF_SOLOIST_SHIM="$work/libpulse.so.0" \
	OF_SOLOIST_CREDENTIAL_SHIM="$work/libsoloist-credential.so.0" \
	OF_SOLOIST_CREDENTIAL=/run/credentials/openframe-spotify-soloist.service/soloist-api-key \
	OF_SOLOIST_BINARY="$work/not-arm" \
	"$root/spotify-soloist/soloist-qemu" --version >"$work/bad.out" 2>&1; then
	bad "wrapper accepted a non-ARM Soloist ELF"
fi
grep -qi 'not a little-endian hard-float ARM32 ELF' "$work/bad.out" ||
	bad "wrong Soloist architecture error was not clear"
cp "$work/libpulse.so.0" "$work/bad-shim"
printf '\003\000' | dd of="$work/bad-shim" bs=1 seek=18 conv=notrunc status=none
if OF_SOLOIST_HOST_ARCH=i386 OF_SOLOIST_QEMU_BIN="$work/qemu" \
	OF_SOLOIST_SYSROOT="$runtime" OF_SOLOIST_SHIM="$work/bad-shim" \
	OF_SOLOIST_CREDENTIAL_SHIM="$work/libsoloist-credential.so.0" \
	OF_SOLOIST_CREDENTIAL=/run/credentials/openframe-spotify-soloist.service/soloist-api-key \
	OF_SOLOIST_BINARY="$work/soloist" \
	"$root/spotify-soloist/soloist-qemu" --version >"$work/shim.out" 2>&1; then
	bad "wrapper accepted a non-ARM shim"
fi

# Execute the interposer in a real ARM guest. The host qemu-arm command contains
# only a credential path; the key appears in Soloist's guest argv.
cat > "$work/guest-argv.c" <<'GUEST'
#include <stdio.h>

int
main(int argc, char **argv)
{
	int i;

	for (i = 0; i < argc; i++)
		printf("%s\n", argv[i]);
	return 0;
}
GUEST
arm-linux-gnueabihf-gcc -Os -Wall -Wextra -Werror -shared -fPIC \
	-o "$work/credential-real.so" \
	"$root/spotify-soloist/soloist-credential.c" -ldl
arm-linux-gnueabihf-gcc -Os -Wall -Wextra -Werror \
	-o "$work/guest-argv" "$work/guest-argv.c"
printf 'guest-only-credential\n' > "$work/guest-credential"
chmod 0600 "$work/guest-credential"
qemu-arm -L /usr/arm-linux-gnueabihf \
	-E "LD_PRELOAD=$work/credential-real.so" \
	-E "OF_SOLOIST_CREDENTIAL=$work/guest-credential" \
	"$work/guest-argv" --device-name 'Open Frame' >"$work/guest-argv.out"
grep -qx -- '--api-key' "$work/guest-argv.out" &&
	grep -qx 'guest-only-credential' "$work/guest-argv.out" &&
	grep -qx 'Open Frame' "$work/guest-argv.out" ||
	bad "credential interposer did not inject the guest API key"
expected=$(printf '%s\n' \
	"$work/guest-argv" --api-key guest-only-credential \
	--device-name 'Open Frame')
[ "$(cat "$work/guest-argv.out")" = "$expected" ] ||
	bad "credential interposer changed guest argv order"
printf 'first\nsecond\n' > "$work/bad-credential"
if qemu-arm -L /usr/arm-linux-gnueabihf \
	-E "LD_PRELOAD=$work/credential-real.so" \
	-E "OF_SOLOIST_CREDENTIAL=$work/bad-credential" \
	"$work/guest-argv" >"$work/bad-credential.out" 2>&1; then
	bad "credential interposer accepted a multiline key"
fi
grep -q 'one non-empty line' "$work/bad-credential.out" ||
	bad "invalid credential did not fail clearly"
printf 'before\000after\n' > "$work/nul-credential"
if qemu-arm -L /usr/arm-linux-gnueabihf \
	-E "LD_PRELOAD=$work/credential-real.so" \
	-E "OF_SOLOIST_CREDENTIAL=$work/nul-credential" \
	"$work/guest-argv" >"$work/nul-credential.out" 2>&1; then
	bad "credential interposer accepted an embedded NUL"
fi
grep -q 'NUL byte' "$work/nul-credential.out" ||
	bad "embedded NUL failure was not explicit"

# The ARM guest must transport PCM over AF_UNIX to a native host helper. The
# helper is given a mock aplay only for this test; production fixes it to
# /usr/bin/aplay -D default.
cat > "$work/host-audio-test.c" <<'HOSTAUDIO'
#include "host_pcm.h"

#include <stdio.h>

int
main(void)
{
	snd_pcm_t *pcm = NULL;
	snd_pcm_hw_params_t *hw = NULL;
	float samples[32] = { 0 };
	snd_pcm_uframes_t period = 32;

	if (snd_pcm_open(&pcm, "default", SND_PCM_STREAM_PLAYBACK, 0) < 0 ||
	    snd_pcm_hw_params_malloc(&hw) < 0 ||
	    snd_pcm_hw_params_any(pcm, hw) < 0 ||
	    snd_pcm_hw_params_set_access(pcm, hw,
		SND_PCM_ACCESS_RW_INTERLEAVED) < 0 ||
	    snd_pcm_hw_params_set_format(pcm, hw, SND_PCM_FORMAT_FLOAT_LE) < 0 ||
	    snd_pcm_hw_params_set_rate(pcm, hw, 44100, 0) < 0 ||
	    snd_pcm_hw_params_set_channels(pcm, hw, 2) < 0 ||
	    snd_pcm_hw_params_set_period_size_near(pcm, hw, &period, NULL) < 0 ||
	    snd_pcm_hw_params_set_buffer_size(pcm, hw, 128) < 0 ||
	    snd_pcm_hw_params(pcm, hw) < 0 ||
	    snd_pcm_prepare(pcm) < 0 ||
	    snd_pcm_writei(pcm, samples, 16) != 16 ||
	    snd_pcm_close(pcm) < 0)
		return 1;
	snd_pcm_hw_params_free(hw);
	return 0;
}
HOSTAUDIO
arm-linux-gnueabihf-gcc -Os -Wall -Wextra -Werror \
	-I"$root/spotify-soloist" \
	-I"$root/spotify-soloist/apulse-guest/src" \
	-o "$work/host-audio-test" \
	"$work/host-audio-test.c" \
	"$root/spotify-soloist/apulse-guest/src/host_pcm.c"
gcc -O2 -Wall -Wextra -Werror -I"$root/spotify-soloist" \
	-o "$work/soloist-audio-host" "$root/spotify-soloist/soloist-audio-host.c"
cat > "$work/aplay-mock" <<'APLAY'
#!/bin/sh
exec cat > "$OF_TEST_AUDIO_OUT"
APLAY
chmod 0755 "$work/aplay-mock"
: > "$work/audio.raw"
OF_SOLOIST_APLAY_BIN="$work/aplay-mock" \
	OF_TEST_AUDIO_OUT="$work/audio.raw" \
	"$work/soloist-audio-host" "$work/audio.sock" \
	>"$work/audio-host.out" 2>&1 &
audio_host=$!
for _ in $(seq 1 100); do
	[ -S "$work/audio.sock" ] && break
	sleep 0.01
done
[ -S "$work/audio.sock" ] || bad "host audio helper did not create its socket"
qemu-arm -L /usr/arm-linux-gnueabihf \
	-E "OF_SOLOIST_AUDIO_SOCKET=$work/audio.sock" \
	"$work/host-audio-test"
for _ in $(seq 1 100); do
	[ "$(stat -c %s "$work/audio.raw")" -eq 128 ] && break
	sleep 0.01
done
kill "$audio_host"
wait "$audio_host" || true
[ "$(stat -c %s "$work/audio.raw")" -eq 128 ] ||
	{ cat "$work/audio-host.out" >&2; bad "host audio bridge changed or dropped ARM guest PCM frames"; }
grep -q 'format=FLOAT_LE rate=44100 channels=2' "$work/audio-host.out" ||
	bad "host audio bridge did not receive PCM format metadata"

# Exercise the ZeroConf guard through real socket I/O under the ARM preload.
# The duplicate is consumed at the guest libc boundary and answered with the
# protocol's normal status 101 response; a different user and malformed input
# continue to the server.
cat > "$work/zeroconf-guard.c" <<'ZEROCONF'
#define _GNU_SOURCE

#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <unistd.h>

static int
check(int condition, const char *message)
{
	if (!condition) {
		fprintf(stderr, "zeroconf test: %s\n", message);
		return 1;
	}
	return 0;
}

static int
send_all(int fd, const char *value, size_t length)
{
	size_t sent = 0;

	while (sent < length) {
		ssize_t n = send(fd, value + sent, length - sent, 0);
		if (n <= 0)
			return -1;
		sent += (size_t)n;
	}
	return 0;
}

static int
make_request(char *request, size_t size, const char *user)
{
	const char body_prefix[] =
		"action=addUser&blob=secret-blob&clientKey=client-secret&tokenType=accesstoken&userName=";
	size_t body_length = strlen(body_prefix) + strlen(user);

	return snprintf(request, size,
		"POST /zc HTTP/1.1\r\n"
		"Host: localhost\r\n"
		"Content-Type: application/x-www-form-urlencoded\r\n"
		"Content-Length: %zu\r\n"
		"Connection: close\r\n\r\n%s%s",
		body_length, body_prefix, user);
}

int
main(void)
{
	static const char ok[] =
		"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
		"Content-Length: 82\r\nConnection: close\r\n\r\n"
		"{\"status\":101,\"statusString\":\"OK\",\"spotifyError\":0,"
		"\"responseSource\":\"Soloist\"}";
	int pair[2];
	char request[2048];
	char received[4096];
	ssize_t n;
	int length;
	int failed = 0;

	if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair) != 0)
		return 2;

	length = make_request(request, sizeof(request), "dv%70aassen");
	failed |= check(send_all(pair[0], request, (size_t)length) == 0,
		"first request send failed");
	n = recv(pair[1], received, sizeof(received), 0);
	failed |= check(n == length, "first addUser did not pass through");
	failed |= check(send_all(pair[1], ok, sizeof(ok) - 1) == 0,
		"success response send failed");
	n = recv(pair[0], received, sizeof(received), 0);
	failed |= check(n > 0, "success response was not received");

	length = make_request(request, sizeof(request), "dvpaassen");
	failed |= check(send_all(pair[0], request, (size_t)length) == 0,
		"duplicate request send failed");
	n = recv(pair[1], received, sizeof(received), 0);
	failed |= check(n == 0, "same-user addUser reached the server");
	n = recv(pair[0], received, sizeof(received), 0);
	failed |= check(n > 0 &&
		memmem(received, (size_t)n, "\"status\":101", 12) &&
		!memmem(received, (size_t)n, "secret-blob", 11),
		"duplicate did not receive a credential-free status 101");

	close(pair[0]);
	close(pair[1]);
	failed |= check(socketpair(AF_UNIX, SOCK_STREAM, 0, pair) == 0,
		"partial duplicate socket setup failed");
	failed |= check(send_all(pair[0], request, 31) == 0,
		"partial duplicate prefix send failed");
	n = recv(pair[1], received, sizeof(received), 0);
	failed |= check(n > 0, "partial request prefix did not pass through");
	failed |= check(send_all(pair[0], request + 31, (size_t)length - 31) == 0,
		"partial duplicate suffix send failed");
	n = recv(pair[1], received, sizeof(received), 0);
	failed |= check(n == 0, "completed duplicate partial request reached server");
	n = recv(pair[0], received, sizeof(received), 0);
	failed |= check(n > 0 &&
		memmem(received, (size_t)n, "\"status\":101", 12),
		"partial duplicate did not receive status 101");

	close(pair[0]);
	close(pair[1]);
	failed |= check(socketpair(AF_UNIX, SOCK_STREAM, 0, pair) == 0,
		"different-user socket setup failed");
	length = make_request(request, sizeof(request), "other-user");
	failed |= check(send_all(pair[0], request, (size_t)length) == 0,
		"different-user request send failed");
	n = recv(pair[1], received, sizeof(received), 0);
	failed |= check(n == length, "different user was incorrectly suppressed");

	failed |= check(send_all(pair[0],
		"POST /zc HTTP/1.1\r\nContent-Length: 15\r\n\r\nuserName=broken",
		sizeof("POST /zc HTTP/1.1\r\nContent-Length: 15\r\n\r\nuserName=broken") - 1)
		== 0, "malformed request send failed");
	n = recv(pair[1], received, sizeof(received), 0);
	failed |= check(n > 0, "malformed request did not pass through");

	failed |= check(send_all(pair[0],
		"POST /zc HTTP/1.1\r\nContent-Length: 17\r\n\r\naction=resetUsers",
		sizeof("POST /zc HTTP/1.1\r\nContent-Length: 17\r\n\r\naction=resetUsers") - 1)
		== 0, "reset request send failed");
	n = recv(pair[1], received, sizeof(received), 0);
	failed |= check(n > 0, "resetUsers did not pass through");

	length = make_request(request, sizeof(request), "other-user");
	failed |= check(send_all(pair[0], request, (size_t)length) == 0,
		"post-reset request send failed");
	n = recv(pair[1], received, sizeof(received), 0);
	failed |= check(n == length, "resetUsers did not clear same-user guard");

	close(pair[0]);
	close(pair[1]);
	return failed ? 1 : 0;
}
ZEROCONF
arm-linux-gnueabihf-gcc -Os -Wall -Wextra -Werror \
	-o "$work/zeroconf-guard" "$work/zeroconf-guard.c"
qemu-arm -L /usr/arm-linux-gnueabihf \
	-E "LD_PRELOAD=$work/credential-real.so" \
	-E "OF_SOLOIST_CREDENTIAL=$work/guest-credential" \
	"$work/zeroconf-guard" ||
	bad "ZeroConf duplicate addUser guard failed"

# Persistent service state survives the short pending window. Exercise recvmsg
# and every response write path against a complete getInfo response.
cat > "$work/persistent-guard.c" <<'PERSISTENT'
#define _GNU_SOURCE

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/uio.h>
#include <unistd.h>

static int
check(int condition, const char *message)
{
	if (!condition) {
		fprintf(stderr, "persistent guard test: %s\n", message);
		return 1;
	}
	return 0;
}

static int
send_all(int fd, const char *value, size_t length)
{
	size_t sent = 0;

	while (sent < length) {
		ssize_t n = write(fd, value + sent, length - sent);
		if (n <= 0)
			return -1;
		sent += (size_t)n;
	}
	return 0;
}

static int
make_add_user(char *request, size_t size, const char *user)
{
	static const char prefix[] =
		"action=addUser&blob=secret-blob&clientKey=client-secret&"
		"tokenType=accesstoken&userName=";
	size_t body_length = sizeof(prefix) - 1 + strlen(user);

	return snprintf(request, size,
		"POST /zc HTTP/1.1\r\nContent-Length: %zu\r\n\r\n%s%s",
		body_length, prefix, user);
}

static int
get_info(int mode)
{
	static const char request[] =
		"GET /zc?action=getInfo HTTP/1.1\r\nHost: localhost\r\n\r\n";
	static const char body[] =
		"{\"status\":101,\"activeUser\":\"\",\"deviceType\":\"Connect\"}";
	static const char expected[] =
		"\"activeUser\":\"persisted-user\"";
	char response[1024];
	char received[2048];
	char request_buffer[1024];
	struct iovec input = { request_buffer, sizeof(request_buffer) };
	struct msghdr message = { 0 };
	struct iovec vectors[2];
	int pair[2];
	int length;
	ssize_t n;
	int failed = 0;

	length = snprintf(response, sizeof(response),
		"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
		"Content-Length: %zu\r\n\r\n%s", strlen(body), body);
	failed |= check(socketpair(AF_UNIX, SOCK_STREAM, 0, pair) == 0,
		"getInfo socket setup failed");
	failed |= check(send_all(pair[0], request, sizeof(request) - 1) == 0,
		"getInfo request send failed");
	message.msg_iov = &input;
	message.msg_iovlen = 1;
	n = recvmsg(pair[1], &message, 0);
	failed |= check(n == (ssize_t)(sizeof(request) - 1),
		"recvmsg did not observe the complete getInfo request");
	vectors[0].iov_base = response;
	vectors[0].iov_len = (size_t)length / 2;
	vectors[1].iov_base = response + vectors[0].iov_len;
	vectors[1].iov_len = (size_t)length - vectors[0].iov_len;
	if (mode == 0)
		n = write(pair[1], response, (size_t)length);
	else if (mode == 1)
		n = writev(pair[1], vectors, 2);
	else {
		struct iovec output = { response, (size_t)length };
		struct msghdr outgoing = { 0 };

		outgoing.msg_iov = &output;
		outgoing.msg_iovlen = 1;
		n = sendmsg(pair[1], &outgoing, 0);
	}
	failed |= check(n > 0, "getInfo response write failed");
	n = recv(pair[0], received, sizeof(received), 0);
	if (check(n > 0, "getInfo response receive failed") ||
	    check(memmem(received, (size_t)n, expected, sizeof(expected) - 1) != NULL,
		"empty activeUser was not filled")) {
		fprintf(stderr, "persistent guard test: response=%.*s\n",
			(int)(n > 0 ? n : 0), received);
		failed = 1;
	}
	failed |= check(!memmem(received, (size_t)n,
		"client-secret", sizeof("client-secret") - 1),
		"getInfo response disclosed request secrets");
	close(pair[0]);
	close(pair[1]);
	return failed ? 1 : 0;
}

int
main(void)
{
	static const char reset[] =
		"POST /zc HTTP/1.1\r\nContent-Length: 17\r\n\r\n"
		"action=resetUsers";
	const char *state_path = getenv("OF_SOLOIST_LOGIN_STATE");
	char request[1024];
	char received[1024];
	int pair[2];
	int length;
	ssize_t n;
	FILE *state;
	int failed = 0;

	failed |= check(state_path != NULL, "login-state path is missing");
	state = fopen(state_path, "w");
	failed |= check(state != NULL, "cannot create login-state");
	if (state) {
		fputs("persisted-user\n", state);
		fclose(state);
	}

	length = make_add_user(request, sizeof(request), "persisted-user");

	failed |= check(socketpair(AF_UNIX, SOCK_STREAM, 0, pair) == 0,
		"persistent duplicate socket setup failed");
	failed |= check(send_all(pair[0], request, (size_t)length) == 0,
		"persistent duplicate send failed");
	n = read(pair[1], received, sizeof(received));
	failed |= check(n == 0, "persistent same-user request reached Soloist");
	n = recv(pair[0], received, sizeof(received), 0);
	failed |= check(n > 0 &&
		memmem(received, (size_t)n, "\"status\":101", 12),
		"persistent duplicate did not receive status 101");
	close(pair[0]);
	close(pair[1]);

	failed |= get_info(0);
	failed |= get_info(1);
	failed |= get_info(2);

	failed |= check(socketpair(AF_UNIX, SOCK_STREAM, 0, pair) == 0,
		"reset socket setup failed");
	failed |= check(send_all(pair[0], reset, sizeof(reset) - 1) == 0,
		"reset request send failed");
	n = recv(pair[1], received, sizeof(received), 0);
	failed |= check(n > 0, "reset request did not pass through");
	failed |= check(access(state_path, F_OK) != 0,
		"reset did not clear runtime login state");
	close(pair[0]);
	close(pair[1]);
	return failed ? 1 : 0;
}
PERSISTENT
arm-linux-gnueabihf-gcc -Os -Wall -Wextra -Werror \
	-o "$work/persistent-guard" "$work/persistent-guard.c"
printf 'persisted-user\n' > "$work/login-state"
qemu-arm -L /usr/arm-linux-gnueabihf \
	-E "LD_PRELOAD=$work/credential-real.so" \
	-E "OF_SOLOIST_CREDENTIAL=$work/guest-credential" \
	-E "OF_SOLOIST_LOGIN_STATE=$work/login-state" \
	-E "APULSE_DIAG=1" \
	"$work/persistent-guard" >"$work/persistent-guard.out" 2>&1 || {
		cat "$work/persistent-guard.out" >&2
		bad "persistent login state or getInfo handling failed"
	}
grep -q 'getInfo response activeUser=empty runtime-fill=applied' \
	"$work/persistent-guard.out" ||
	bad "getInfo diagnostics did not report the safe runtime fill"
! grep -q 'persisted-user' "$work/persistent-guard.out" ||
	bad "getInfo diagnostics disclosed the username"

# Acquisition: no network, mocked curl/tar/version boundaries, with a real tar
# integrity/extraction path. Failed candidates never move the current binary.
acq=$work/acquire
mkdir -p "$acq/fake" "$acq/archive" "$acq/root/bin" "$acq/root/staging"
cat > "$acq/fake/curl" <<'CURL'
#!/bin/sh
[ "${OF_TEST_CURL_FAIL:-0}" -eq 0 ] || exit 22
out=
while [ "$#" -gt 0 ]; do
	if [ "$1" = --output ]; then out=$2; shift 2; else shift; fi
done
[ -n "$out" ] || exit 2
cp "$OF_TEST_ARCHIVE" "$out"
CURL
cat > "$acq/fake/tar" <<'TAR'
#!/bin/sh
[ "${OF_TEST_TAR_FAIL:-0}" -eq 0 ] || exit 2
exec /usr/bin/tar "$@"
TAR
cat > "$acq/fake/version" <<'VERSION'
#!/bin/sh
[ "$1" = --version ] || exit 2
echo "Spotify Soloist 1.3.10 build $(date +%s)"
exit "${OF_TEST_VERSION_STATUS:-0}"
VERSION
chmod 0755 "$acq/fake/curl" "$acq/fake/tar" "$acq/fake/version"
armelf "$acq/archive/soloist"
tar -C "$acq/archive" -czf "$acq/valid.tar.gz" soloist
printf 'previous-known-good\n' > "$acq/root/bin/soloist"
chmod 0755 "$acq/root/bin/soloist"
acq_env=(
	OF_SOLOIST_ROOT="$acq/root"
	OF_SOLOIST_CURL_BIN="$acq/fake/curl"
	OF_SOLOIST_TAR_BIN="$acq/fake/tar"
	OF_SOLOIST_WRAPPER="$acq/fake/version"
	OF_TEST_ARCHIVE="$acq/valid.tar.gz"
)
mkdir -p "$acq/fresh"
fresh_staged=$(env "${acq_env[@]}" OF_SOLOIST_ROOT="$acq/fresh" \
	"$root/spotify-soloist/soloist-acquire" ensure)
[ -z "$fresh_staged" ] && [ -f "$acq/fresh/bin/soloist" ] ||
	bad "first-start ensure did not acquire Soloist"

staged=$(env "${acq_env[@]}" \
	"$root/spotify-soloist/soloist-acquire" stage)
[ -f "$staged" ] || bad "valid acquisition did not leave a staged Soloist"
env "${acq_env[@]}" \
	"$root/spotify-soloist/soloist-acquire" install-staged "$staged"
cmp -s "$acq/root/bin/soloist.bak" <(printf 'previous-known-good\n') ||
	bad "successful replacement did not retain the previous binary"
cmp -s "$acq/root/bin/soloist" "$acq/archive/soloist" ||
	bad "successful replacement did not install the validated binary"

before=$(sha256sum "$acq/root/bin/soloist" | awk '{print $1}')
printf 'not a tar archive\n' > "$acq/corrupt.tar.gz"
if env "${acq_env[@]}" OF_TEST_ARCHIVE="$acq/corrupt.tar.gz" \
	"$root/spotify-soloist/soloist-acquire" install >"$work/corrupt.out" 2>&1; then
	bad "corrupt archive was accepted"
fi
[ "$(sha256sum "$acq/root/bin/soloist" | awk '{print $1}')" = "$before" ] ||
	bad "corrupt archive changed the current Soloist"
grep -qi 'corrupt' "$work/corrupt.out" ||
	bad "corrupt archive did not produce a clear error"

mkdir -p "$acq/wrong"
cp "$acq/archive/soloist" "$acq/wrong/soloist"
printf '\003\000' | dd of="$acq/wrong/soloist" bs=1 seek=18 conv=notrunc status=none
tar -C "$acq/wrong" -czf "$acq/wrong.tar.gz" soloist
if env "${acq_env[@]}" OF_TEST_ARCHIVE="$acq/wrong.tar.gz" \
	"$root/spotify-soloist/soloist-acquire" install >"$work/wrong.out" 2>&1; then
	bad "wrong-architecture archive was accepted"
fi
[ "$(sha256sum "$acq/root/bin/soloist" | awk '{print $1}')" = "$before" ] ||
	bad "wrong architecture changed the current Soloist"
grep -qi 'ARMhf EABI5' "$work/wrong.out" ||
	bad "wrong architecture did not produce a clear EABI error"

if env "${acq_env[@]}" OF_TEST_CURL_FAIL=1 \
	"$root/spotify-soloist/soloist-acquire" install >"$work/download.out" 2>&1; then
	bad "failed download was accepted"
fi
[ "$(sha256sum "$acq/root/bin/soloist" | awk '{print $1}')" = "$before" ] ||
	bad "failed download changed the current Soloist"
if env "${acq_env[@]}" OF_TEST_TAR_FAIL=1 \
	"$root/spotify-soloist/soloist-acquire" install >"$work/tar.out" 2>&1; then
	bad "tar boundary failure was accepted"
fi
[ "$(sha256sum "$acq/root/bin/soloist" | awk '{print $1}')" = "$before" ] ||
	bad "tar boundary failure changed the current Soloist"
if env "${acq_env[@]}" OF_TEST_VERSION_STATUS=10 \
	"$root/spotify-soloist/soloist-acquire" install >"$work/expired.out" 2>&1; then
	bad "expired CDN build was installed"
fi
[ "$(sha256sum "$acq/root/bin/soloist" | awk '{print $1}')" = "$before" ] ||
	bad "expired CDN build changed the current Soloist"
grep -qi 'exited 10' "$work/expired.out" ||
	bad "expired version status was not reported"

# Service passes only the systemd credential path to the direct QEMU wrapper;
# the key itself never enters service arguments or environment.
state=$work/state
mkdir -p "$state/bin"
armelf "$state/bin/soloist"
printf 'Kitchen Frame\n' > "$work/player-name"
cat > "$work/soloist-acquire-mock" <<'ACQUIRE'
#!/bin/sh
[ "$1" = ensure ] || exit 2
echo ensure >> "$OF_SOLOIST_ACQUIRE_LOG"
ACQUIRE
chmod 0755 "$work/soloist-acquire-mock"
cat > "$work/soloist-start" <<'START'
#!/bin/sh
printf 'API_KEY=%s\nOF_SOLOIST_CREDENTIAL=%s\n' \
	"${API_KEY-unset}" "${OF_SOLOIST_CREDENTIAL-unset}" > "$OF_SOLOIST_START_ENV"
printf 'APULSE_DIAG=%s\n' "${APULSE_DIAG-unset}" >> "$OF_SOLOIST_START_ENV"
printf 'OF_SOLOIST_AUDIO_SOCKET=%s\n' "${OF_SOLOIST_AUDIO_SOCKET-unset}" >> "$OF_SOLOIST_START_ENV"
: > "$OF_SOLOIST_START_ARGS"
for arg; do printf '%s\n' "$arg" >> "$OF_SOLOIST_START_ARGS"; done
echo run >> "$OF_SOLOIST_START_COUNT"
echo 'logged in as persistent-service-user'
i=0
while [ "$i" -lt 100 ] && [ ! -s "$OF_SOLOIST_LOGIN_STATE" ]; do
	sleep 0.01
	i=$((i + 1))
done
[ -s "$OF_SOLOIST_LOGIN_STATE" ] &&
	cp "$OF_SOLOIST_LOGIN_STATE" "$OF_SOLOIST_LOGIN_SEEN"
echo 'logged out'
i=0
while [ "$i" -lt 100 ] && [ -e "$OF_SOLOIST_LOGIN_STATE" ]; do
	sleep 0.01
	i=$((i + 1))
done
[ ! -e "$OF_SOLOIST_LOGIN_STATE" ] && : > "$OF_SOLOIST_LOGOUT_SEEN"
START
chmod 0755 "$work/soloist-start"
mkdir -p "$work/runtime"
gcc -O2 -Wall -Wextra -Werror -I"$root/spotify-soloist" \
	-o "$work/soloist-audio-host" "$root/spotify-soloist/soloist-audio-host.c"
OF_SOLOIST_WRAPPER="$work/soloist-start" \
	OF_SOLOIST_ACQUIRE="$work/soloist-acquire-mock" \
	OF_SOLOIST_AUDIO_HELPER="$work/soloist-audio-host" \
	OF_SOLOIST_STATE_DIR="$state" \
	OF_SOLOIST_RUNTIME_DIR="$work/runtime" \
	OF_SOLOIST_LOGIN_STATE="$work/runtime/login-state" \
	OF_SOLOIST_AUDIO_SOCKET="$work/runtime/audio.sock" \
	OF_SOLOIST_PLAYER_NAME="$work/player-name" \
	OF_SOLOIST_CREDENTIAL=/run/credentials/openframe-spotify-soloist.service/soloist-api-key \
	OF_SOLOIST_VERBOSE=1 \
	OF_SOLOIST_START_ENV="$work/start.env" \
	OF_SOLOIST_START_ARGS="$work/start.args" \
	OF_SOLOIST_START_COUNT="$work/start.count" \
	OF_SOLOIST_LOGIN_SEEN="$work/login.seen" \
	OF_SOLOIST_LOGOUT_SEEN="$work/logout.seen" \
	OF_SOLOIST_ACQUIRE_LOG="$work/acquire.log" \
	"$root/spotify-soloist/spotify-soloist-service" >"$work/service.log" 2>&1 || {
		cat "$work/service.log" >&2
		bad "service fixture failed"
	}
[ "$(wc -l < "$work/start.count")" -eq 1 ] || bad "service did not exec exactly one Soloist"
grep -qx ensure "$work/acquire.log" || bad "service did not ensure Soloist before launch"
grep -qx 'API_KEY=unset' "$work/start.env" || bad "API key remained in the service environment"
grep -qx 'OF_SOLOIST_CREDENTIAL=/run/credentials/openframe-spotify-soloist.service/soloist-api-key' \
	"$work/start.env" || bad "service did not pass the credential path"
grep -qx 'APULSE_DIAG=1' "$work/start.env" ||
	bad "verbose mode did not enable APULSE diagnostics"
grep -qx "OF_SOLOIST_AUDIO_SOCKET=$work/runtime/audio.sock" "$work/start.env" ||
	bad "service did not pass the host audio socket"
grep -qx 'persistent-service-user' "$work/login.seen" ||
	bad "service did not persist Soloist's logged-in user"
[ -e "$work/logout.seen" ] ||
	bad "service did not clear the persisted user after logout"
grep -qx 'Kitchen Frame' "$work/start.args" ||
	bad "service did not pass the OpenFrame name"
grep -qx -- '--verbose' "$work/start.args" ||
	bad "service did not pass the supported verbose option"
! grep -q 'private-test-key' "$work/service.log" || bad "API key appeared in service logs"
! grep -q 'soloist-api-key-value' "$work/start.args" ||
	bad "credential contents appeared in service arguments"
grep -qx 'audio.play_bitrate_non_metered_enumeration=1' \
	"$state/data/settings/prefs" &&
	grep -qx 'audio.allow_downgrade=true' "$state/data/settings/prefs" ||
	bad "service did not apply the Joggler startup bitrate cap"

# Expiry: refresh once, restart once, and do not hit the updater again for the
# same expired binary hash.
expiry=$work/expiry
mkdir -p "$expiry/bin"
armelf "$expiry/bin/soloist"
cat > "$work/expiry-soloist" <<'EXPIRY'
#!/bin/sh
echo run >> "$OF_EXPIRY_COUNT"
if [ "${OF_EXPIRY_ALWAYS_10:-0}" -eq 1 ] || [ "$(wc -l < "$OF_EXPIRY_COUNT")" -eq 1 ]; then
	exit 10
fi
exit 0
EXPIRY
cat > "$work/expiry-acquire" <<'ACQUIRE'
#!/bin/sh
echo "$1" >> "$OF_EXPIRY_ACQUIRE_LOG"
exit 0
ACQUIRE
chmod 0755 "$work/expiry-soloist" "$work/expiry-acquire"
OF_SOLOIST_WRAPPER="$work/expiry-soloist" \
	OF_SOLOIST_ACQUIRE="$work/expiry-acquire" \
OF_SOLOIST_AUDIO_HELPER="$work/soloist-audio-host" \
	OF_SOLOIST_STATE_DIR="$expiry" \
OF_SOLOIST_RUNTIME_DIR="$work/expiry-runtime" \
OF_SOLOIST_LOGIN_STATE="$work/expiry-runtime/login-state" \
	OF_EXPIRY_COUNT="$work/expiry.count" \
	OF_EXPIRY_ACQUIRE_LOG="$work/expiry-acquire.log" \
	"$root/spotify-soloist/spotify-soloist-service" >"$work/expiry.out" 2>&1 || {
		cat "$work/expiry.out" >&2
		bad "expiry fixture failed"
	}
[ "$(grep -cx run "$work/expiry.count")" -eq 2 ] ||
	bad "expired Soloist was not restarted exactly once"
[ "$(cat "$work/expiry-acquire.log")" = $'ensure\ninstall' ] ||
	bad "expiry path did not ensure and then refresh once"
! grep -q 'expiry-test-key' "$work/expiry.out" ||
	bad "expiry path logged the API key"

rm -f "$work/expiry.count" "$work/expiry-acquire.log"
sha256sum "$expiry/bin/soloist" | awk '{print $1}' > "$expiry/expiry-refresh.sha256"
OF_SOLOIST_WRAPPER="$work/expiry-soloist" \
	OF_SOLOIST_ACQUIRE="$work/expiry-acquire" \
OF_SOLOIST_AUDIO_HELPER="$work/soloist-audio-host" \
	OF_SOLOIST_STATE_DIR="$expiry" \
OF_SOLOIST_RUNTIME_DIR="$work/expiry-loop-runtime" \
OF_SOLOIST_LOGIN_STATE="$work/expiry-loop-runtime/login-state" \
	OF_EXPIRY_ALWAYS_10=1 \
	OF_EXPIRY_COUNT="$work/expiry.count" \
	OF_EXPIRY_ACQUIRE_LOG="$work/expiry-acquire.log" \
	"$root/spotify-soloist/spotify-soloist-service" >"$work/expiry-loop.out" 2>&1 || true
[ "$(cat "$work/expiry-acquire.log")" = ensure ] ||
	bad "same expired binary was downloaded again automatically"
grep -qi 'refusing another CDN update' "$work/expiry-loop.out" ||
	bad "expiry loop guard did not explain its refusal"

# Package fixture: ARMhf runtime stand-ins keep the test network-free while the
# pinned Pulse source is still cross-compiled and packaged.
fixture=$work/fixture/usr/lib/arm-linux-gnueabihf
mkdir -p "$fixture"
armelf "$fixture/ld-linux-armhf.so.3"
qemu_fixture=$work/qemu-fixture/usr
mkdir -p "$qemu_fixture/bin" "$qemu_fixture/share/doc/qemu-user"
printf '\177ELF\002\001\001\000fixture-i386-qemu-arm\n' > "$qemu_fixture/bin/qemu-arm"
chmod 0755 "$qemu_fixture/bin/qemu-arm"
printf 'fixture Debian qemu copyright\n' > "$qemu_fixture/share/doc/qemu-user/copyright"
mkdir -p "$work/out"
OF_SOLOIST_RUNTIME_ROOT="$work/fixture" \
	OF_SOLOIST_QEMU_ROOT="$work/qemu-fixture" \
	bash "$root/spotify-soloist/build.sh" \
		"$root/spotify-soloist" 26.12.999 "$work/out" >/dev/null
main=$work/out/openframe-spotify-soloist_26.12.999_i386.deb
arm=$work/out/openframe-spotify-soloist-armhf-runtime_26.12.999_all.deb
qemu=$work/out/openframe-spotify-soloist-qemu-arm_26.12.999_i386.deb
[ -f "$main" ] && [ -f "$arm" ] && [ -f "$qemu" ] ||
	bad "build did not produce all three Debian packages"

depends=$(dpkg-deb -f "$main" Depends)
[[ "$depends" == *"openframe-spotify-soloist-armhf-runtime (= 26.12.999)"* ]] ||
	bad "main package does not pin its ARM runtime"
[[ "$depends" == *"openframe-spotify-soloist-qemu-arm (= 26.12.999)"* &&
	"$depends" != *" qemu-user"* && "$depends" == *alsa-utils* ]] ||
	bad "main package does not pin the private QEMU/ALSA dependencies"
[[ "$depends" == *curl* && "$depends" == *tar* ]] ||
	bad "main package is missing downloader/archive dependencies"
! printf '%s\n' "$depends" |
	grep -Eq '(^|,)[[:space:]]*file([[:space:](]|,|$)' ||
	bad "main package still depends on the unused file utility"
[[ "$depends" != *pulseaudio* && "$depends" != *pipewire* &&
	"$depends" != *ffmpeg* && "$depends" != *ofapp-lyrion* ]] ||
	bad "package still pulls the obsolete daemon/LMS/relay path"
[ "$(dpkg-deb -f "$main" Breaks)" = qemu-user-binfmt ] ||
	bad "package does not exclude system-wide binfmt"
[ "$(dpkg-deb -f "$qemu" Architecture)" = i386 ] &&
	[ "$(dpkg-deb -f "$qemu" Installed-Size)" -le 40960 ] ||
	bad "private qemu-arm package is not an i386 package below 40 MiB"
[ -z "$(dpkg-deb -f "$qemu" Depends)" ] ||
	bad "private static qemu-arm unexpectedly added host library dependencies"
qemu_contents=$(dpkg-deb --contents "$qemu")
grep -q 'usr/lib/openframe-spotify-soloist/qemu/qemu-arm' <<< "$qemu_contents" ||
	bad "private qemu-arm binary is missing"
! grep -qE '/usr/bin/qemu-(armeb|armel|armhf|mips|riscv)' <<< "$qemu_contents" ||
	bad "private QEMU package contains unused emulator targets"
grep -q 'debian-package.sha256' <<< "$qemu_contents" &&
	grep -q 'debian-copyright' <<< "$qemu_contents" ||
	bad "private QEMU provenance is incomplete"
contents=$(dpkg-deb --contents "$main")
grep -q 'openframe-spotify-soloist.service' <<< "$contents" &&
	grep -q 'spotify-soloist-service' <<< "$contents" &&
	grep -q 'shim/libpulse.so.0' <<< "$contents" &&
	grep -q 'shim/libsoloist-credential.so.0' <<< "$contents" &&
	grep -q 'soloist-audio-host' <<< "$contents" &&
	grep -q 'soloist-acquire' <<< "$contents" ||
	bad "service or pinned shim is missing from package"
! grep -q 'soloist-launcher' <<< "$contents" ||
	bad "obsolete guest launcher was packaged"
grep -q 'ld-linux-armhf.so.3' < <(dpkg-deb --contents "$arm") ||
	bad "isolated ARM loader is missing from runtime package"
! grep -qE '/(bin/soloist|soloist-armhf)$' <<< "$contents" ||
	bad "proprietary Soloist binary was packaged"
grep -qE -- '-rw------- .* \.?/etc/openframe-spotify-soloist/api-key' <<< "$contents" ||
	bad "API key conffile is not mode 0600"
grep -qE -- '-rw------- .* \.?/etc/openframe-spotify-soloist/service.env' <<< "$contents" ||
	bad "verbose environment conffile is not mode 0600"
dpkg-deb -x "$main" "$work/extracted"
readelf -d "$work/extracted/usr/lib/openframe-spotify-soloist/shim/libpulse.so.0" |
	grep -q '(SONAME).*\\[libpulse.so.0\\]' ||
	bad "Pulse shim has no SONAME for Soloist dlopen"
cat > "$work/dlopen-pulse.c" <<'DLOPEN'
#include <dlfcn.h>
#include <stdio.h>

int
main(void)
{
	void *handle = dlopen("libpulse.so.0", RTLD_NOW);

	if (!handle) {
		fprintf(stderr, "%s\n", dlerror());
		return 1;
	}
	if (!dlsym(handle, "pa_context_new"))
		return 1;
	dlclose(handle);
	return 0;
}
DLOPEN
arm-linux-gnueabihf-gcc -Os -Wall -Wextra -Werror \
	-o "$work/dlopen-pulse" "$work/dlopen-pulse.c" -ldl
qemu-arm -L /usr/arm-linux-gnueabihf \
	-E "LD_LIBRARY_PATH=$work/extracted/usr/lib/openframe-spotify-soloist/shim:/usr/arm-linux-gnueabihf" \
	"$work/dlopen-pulse" ||
	bad "installed libpulse shim cannot be loaded by its runtime name"
for script in \
	"$work/extracted/usr/lib/openframe-spotify-soloist/soloist-qemu" \
	"$work/extracted/usr/lib/openframe-spotify-soloist/soloist-acquire" \
	"$work/extracted/usr/lib/openframe-spotify-soloist/spotify-soloist-service" \
	"$work/extracted/usr/local/sbin/of-spotify-soloist"; do
	! grep -Eq '(^|[;&|()[:space:]])(/usr/bin/)?file([[:space:]]|$)' "$script" ||
		bad "installed script invokes the unavailable file utility: $script"
done
! grep -q '^ConditionPathExists=.*/bin/soloist$' \
	"$work/extracted/usr/lib/systemd/system/openframe-spotify-soloist.service" ||
	bad "service condition still prevents automatic binary acquisition"
grep -q '^LoadCredential=soloist-api-key:/etc/openframe-spotify-soloist/api-key$' \
	"$work/extracted/usr/lib/systemd/system/openframe-spotify-soloist.service" ||
	bad "service does not load the API key as a systemd credential"
grep -q '^Environment=OF_SOLOIST_CREDENTIAL=%d/soloist-api-key$' \
	"$work/extracted/usr/lib/systemd/system/openframe-spotify-soloist.service" ||
	bad "service does not expose only the credential path"
grep -q '^EnvironmentFile=-/etc/openframe-spotify-soloist/service.env$' \
	"$work/extracted/usr/lib/systemd/system/openframe-spotify-soloist.service" ||
	bad "service does not read the protected verbose setting"
! grep -q '^StandardInput=' \
	"$work/extracted/usr/lib/systemd/system/openframe-spotify-soloist.service" ||
	bad "service still streams the API key over stdin"
[ ! -s "$work/extracted/etc/openframe-spotify-soloist/api-key" ] ||
	bad "package contains an API key"
[ "$(cat "$work/extracted/etc/openframe-spotify-soloist/service.env")" = \
	$'OF_SOLOIST_VERBOSE=0\nOF_SOLOIST_QUALITY=low' ] ||
	bad "package did not default verbose off and Joggler quality low"
[ -x "$work/extracted/usr/lib/openframe-spotify-soloist/soloist-preferences" ] ||
	bad "package omitted the Soloist startup preference helper"
credential_shim=$work/extracted/usr/lib/openframe-spotify-soloist/shim/libsoloist-credential.so.0
[ "$(od -An -tx1 -j18 -N2 "$credential_shim" | tr -d '[:space:]')" = 2800 ] &&
	[ $(( $(od -An -tu4 -j36 -N4 "$credential_shim" | tr -d '[:space:]') & 1024 )) -ne 0 ] ||
	bad "packaged credential interposer is not hard-float ARM32"
audio_helper=$work/extracted/usr/lib/openframe-spotify-soloist/soloist-audio-host
[ "$(od -An -tx1 -j4 -N1 "$audio_helper" | tr -d '[:space:]')" = 01 ] &&
	[ "$(od -An -tx1 -j18 -N2 "$audio_helper" | tr -d '[:space:]')" = 0300 ] ||
	bad "packaged host audio helper is not i386 ELF"
source_revision=$(tr -d '[:space:]' < \
	"$work/extracted/usr/lib/openframe-spotify-soloist/shim/SOURCE_REVISION")
[ "$source_revision" = f0924e7a8702c34e12a625908bf1dbfbc3687461 ] ||
	bad "pinned shim source revision was not packaged"
grep -q 'f0924e7a8702c34e12a625908bf1dbfbc3687461' \
	"$root/spotify-soloist/build.sh" ||
	bad "production shim source revision is not pinned"
echo "spotify-soloist: direct QEMU, single exec, shim pin and package checks pass"
