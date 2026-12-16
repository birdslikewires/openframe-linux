#define _GNU_SOURCE

#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define MAX_KEY 4096
#define MAX_REQUEST 65536
#define MAX_RESPONSE 8192
#define MAX_USER 256
#define MAX_FDS 64
#define PENDING_MS 60000

typedef int (*main_fn)(int, char **, char **);
typedef int (*libc_start_main_fn)(main_fn, int, char **, void (*)(void),
	void (*)(void), void (*)(void), void *);

static main_fn real_main;

typedef ssize_t (*send_fn)(int, const void *, size_t, int);
typedef ssize_t (*sendto_fn)(int, const void *, size_t, int,
	const struct sockaddr *, socklen_t);
typedef ssize_t (*recv_fn)(int, void *, size_t, int);
typedef ssize_t (*recvfrom_fn)(int, void *, size_t, int,
	struct sockaddr *, socklen_t *);

struct request_state {
	int fd;
	int bypass;
	int suppressed;
	size_t request_used;
	size_t response_used;
	char request[MAX_REQUEST + 1];
	char response[MAX_RESPONSE + 1];
	char user[MAX_USER];
};

enum login_state {
	LOGIN_NONE,
	LOGIN_PENDING,
	LOGIN_ACCEPTED
};

static struct request_state requests[MAX_FDS];
static char active_user[MAX_USER];
static enum login_state active_state;
static long long pending_until_ms;
static int hook_lock;

static void
fail(const char *message)
{
	fprintf(stderr, "soloist-credential: %s\n", message);
	_exit(78);
}

static void
lock_hooks(void)
{
	while (__atomic_exchange_n(&hook_lock, 1, __ATOMIC_ACQUIRE))
		;
}

static void
unlock_hooks(void)
{
	__atomic_store_n(&hook_lock, 0, __ATOMIC_RELEASE);
}

static long long
now_ms(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static struct request_state *
state_for(int fd)
{
	int i;

	for (i = 0; i < MAX_FDS; i++)
		if (requests[i].fd == fd)
			return &requests[i];
	for (i = 0; i < MAX_FDS; i++) {
		if (!requests[i].fd) {
			requests[i].fd = fd;
			return &requests[i];
		}
	}
	return NULL;
}

static struct request_state *
state_find(int fd)
{
	int i;

	for (i = 0; i < MAX_FDS; i++)
		if (requests[i].fd == fd)
			return &requests[i];
	return NULL;
}

static void
clear_state(struct request_state *state)
{
	memset(state, 0, sizeof(*state));
}

static void
bypass_request(struct request_state *state)
{
	memset(state->request, 0, state->request_used);
	state->request_used = 0;
	state->bypass = 1;
}

static int
hex_value(char c)
{
	if (c >= '0' && c <= '9')
		return c - '0';
	if (c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	if (c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	return -1;
}

static int
url_decode(const char *value, size_t value_len, char *out, size_t out_size)
{
	size_t i = 0;
	size_t used = 0;

	while (i < value_len) {
		int c = (unsigned char)value[i++];

		if (c == '+')
			c = ' ';
		else if (c == '%') {
			int high;
			int low;

			if (i + 1 >= value_len)
				return -1;
			high = hex_value(value[i]);
			low = hex_value(value[i + 1]);
			if (high < 0 || low < 0)
				return -1;
			c = high * 16 + low;
			i += 2;
		}
		if (c == 0 || used + 1 >= out_size)
			return -1;
		out[used++] = (char)c;
	}
	out[used] = '\0';
	return (int)used;
}

static int
form_field(const char *form, size_t form_len, const char *name,
	char *value, size_t value_size)
{
	size_t name_len = strlen(name);
	const char *field = form;
	const char *end = form + form_len;

	while (field < end) {
		const char *separator = memchr(field, '&', (size_t)(end - field));
		const char *field_end = separator ? separator : end;
		const char *equals = memchr(field, '=', (size_t)(field_end - field));

		if (equals && (size_t)(equals - field) == name_len &&
		    memcmp(field, name, name_len) == 0) {
			return value ? url_decode(equals + 1,
				(size_t)(field_end - equals - 1), value, value_size) : 1;
		}
		if (!separator)
			break;
		field = separator + 1;
	}
	return -1;
}

static int
same_user(const char *left, const char *right)
{
	while (*left && *right) {
		unsigned char a = (unsigned char)*left++;
		unsigned char b = (unsigned char)*right++;

		if (a >= 'A' && a <= 'Z')
			a = (unsigned char)(a + 'a' - 'A');
		if (b >= 'A' && b <= 'Z')
			b = (unsigned char)(b + 'a' - 'A');
		if (a != b)
			return 0;
	}
	return *left == *right;
}

static int
parse_size(const char *request, const char *headers_end)
{
	const char *line = request;
	const char *line_end;

	while (line < headers_end) {
		line_end = strstr(line, "\r\n");
		if (!line_end || line_end > headers_end)
			return -1;
		if ((size_t)(line_end - line) > 15 &&
		    strncasecmp(line, "Content-Length:", 15) == 0) {
			char *end;
			long length = strtol(line + 15, &end, 10);

			while (end < line_end && *end == ' ')
				end++;
			if (end != line_end || length < 0 || length > MAX_REQUEST)
				return -1;
			return (int)length;
		}
		line = line_end + 2;
	}
	return -1;
}

static int
request_complete(struct request_state *state)
{
	char *headers_end;
	char *line_end;
	int content_length;

	state->request[state->request_used] = '\0';
	line_end = strstr(state->request, "\r\n");
	headers_end = strstr(state->request, "\r\n\r\n");
	if (!line_end)
		return 0;
	if (memcmp(state->request, "GET ", 4) != 0 &&
	    memcmp(state->request, "POST ", 5) != 0) {
		bypass_request(state);
		return 0;
	}
	if (!headers_end) {
		if (state->request_used >= 16384)
			bypass_request(state);
		return 0;
	}
	content_length = parse_size(state->request, headers_end);
	if (content_length < 0) {
		if (memcmp(state->request, "GET ", 4) == 0)
			content_length = 0;
		else {
			bypass_request(state);
			return 0;
		}
	}
	if ((size_t)(headers_end + 4 - state->request) + (size_t)content_length >
	    state->request_used)
		return 0;
	return 1;
}

static int
request_user(struct request_state *state, char *user, int reset_user)
{
	char *headers_end = strstr(state->request, "\r\n\r\n");
	char *line_end = strstr(state->request, "\r\n");
	char *query = memchr(state->request, '?', (size_t)(line_end - state->request));
	char *target_end = query ?
		memchr(query, ' ', (size_t)(line_end - query)) : NULL;
	char *body = headers_end ? headers_end + 4 : NULL;
	size_t body_len = body ? state->request_used -
		(size_t)(body - state->request) : 0;
	int content_length;
	size_t query_len = query && target_end ?
		(size_t)(target_end - query - 1) : 0;
	char action[32];
	int action_len;
	int query_has_action = 0;

	(void)reset_user;
	if (!headers_end || !line_end)
		return 0;
	content_length = parse_size(state->request, headers_end);
	if (body && content_length >= 0 && (size_t)content_length < body_len)
		body_len = (size_t)content_length;
	action_len = form_field(body, body_len, "action", action, sizeof(action));
	if (action_len < 0 && query) {
		action_len = form_field(query + 1, query_len,
			"action", action, sizeof(action));
		query_has_action = 1;
	}
	if (action_len >= 0 && strcmp(action, "resetUsers") == 0) {
		active_state = LOGIN_NONE;
		active_user[0] = '\0';
		pending_until_ms = 0;
		return 0;
	}
	if (action_len < 0 || strcmp(action, "addUser") != 0)
		return 0;
	if (form_field(body, body_len, "userName", user, MAX_USER) <= 0 ||
	    form_field(body, body_len, "blob", NULL, 0) < 0 ||
	    form_field(body, body_len, "clientKey", NULL, 0) < 0 ||
	    form_field(body, body_len, "tokenType", NULL, 0) < 0)
		return 0;
	(void)query_has_action;
	return 1;
}

static int
send_zeroconf_ok(int fd)
{
	static const char body[] =
		"{\"status\":101,\"statusString\":\"OK\",\"spotifyError\":0,"
		"\"responseSource\":\"OpenFrame\"}";
	char response[512];
	send_fn real_send = (send_fn)dlsym(RTLD_NEXT, "send");
	int length = snprintf(response, sizeof(response),
		"HTTP/1.1 200 OK\r\n"
		"Server: Core Playback SDK\r\n"
		"Content-Type: application/json\r\n"
		"Content-Security-Policy: frame-ancestors 'none';\r\n"
		"Content-Length: %zu\r\n"
		"Connection: close\r\n"
		"\r\n%s", strlen(body), body);
	size_t sent = 0;

	if (!real_send || length <= 0 || (size_t)length >= sizeof(response))
		return -1;
	while (sent < (size_t)length) {
		ssize_t n = real_send(fd, response + sent,
			(size_t)length - sent, MSG_NOSIGNAL);
		if (n <= 0)
			return -1;
		sent += (size_t)n;
	}
	return 0;
}

static int
guard_request(struct request_state *state)
{
	char user[MAX_USER];
	long long now;

	if (!request_user(state, user, 0))
		return 0;
	strncpy(state->user, user, sizeof(state->user) - 1);
	state->user[sizeof(state->user) - 1] = '\0';
	state->response_used = 0;
	state->response[0] = '\0';
	now = now_ms();
	if (active_state != LOGIN_NONE && same_user(active_user, user) &&
	    (active_state == LOGIN_ACCEPTED || now <= pending_until_ms)) {
		state->suppressed = 1;
		send_zeroconf_ok(state->fd);
		return 1;
	}
	strncpy(active_user, user, sizeof(active_user) - 1);
	active_user[sizeof(active_user) - 1] = '\0';
	active_state = LOGIN_PENDING;
	pending_until_ms = now + PENDING_MS;
	return 0;
}

static ssize_t
guard_receive(int fd, void *buffer, size_t length, int flags,
	ssize_t received)
{
	struct request_state *state;

	(void)length;
	if (received <= 0 || (flags & MSG_PEEK))
		return received;
	lock_hooks();
	state = state_for(fd);
	if (state && !state->suppressed && !state->bypass) {
		if ((size_t)received > MAX_REQUEST - state->request_used) {
			bypass_request(state);
		} else {
			memcpy(state->request + state->request_used, buffer,
				(size_t)received);
			state->request_used += (size_t)received;
			if (request_complete(state)) {
				int suppressed = guard_request(state);

				memset(state->request, 0, state->request_used);
				state->request_used = 0;
				if (suppressed) {
					unlock_hooks();
					return 0;
				}
			}
		}
	}
	unlock_hooks();
	return received;
}

static void
guard_response(int fd, const void *buffer, size_t length)
{
	struct request_state *state;

	lock_hooks();
	state = state_find(fd);
	if (!state || state->suppressed || !state->user[0]) {
		unlock_hooks();
		return;
	}
	if (length > MAX_RESPONSE - state->response_used)
		state->response_used = MAX_RESPONSE;
	else {
		memcpy(state->response + state->response_used, buffer, length);
		state->response_used += length;
	}
	state->response[state->response_used] = '\0';
	if (strstr(state->response, "\"status\":101") ||
	    strstr(state->response, "\"status\": 101")) {
		if (same_user(active_user, state->user)) {
			active_state = LOGIN_ACCEPTED;
			pending_until_ms = 0;
		}
	} else if (strstr(state->response, "\"status\"") &&
	    strstr(state->response, "spotifyError")) {
		if (same_user(active_user, state->user)) {
			active_state = LOGIN_NONE;
			active_user[0] = '\0';
			pending_until_ms = 0;
		}
	}
	unlock_hooks();
}

ssize_t
recv(int fd, void *buffer, size_t length, int flags)
{
	recv_fn real_recv = (recv_fn)dlsym(RTLD_NEXT, "recv");
	ssize_t received;

	if (!real_recv)
		return -1;
	received = real_recv(fd, buffer, length, flags);
	return guard_receive(fd, buffer, length, flags, received);
}

ssize_t
recvfrom(int fd, void *buffer, size_t length, int flags,
	struct sockaddr *address, socklen_t *address_len)
{
	recvfrom_fn real_recvfrom = (recvfrom_fn)dlsym(RTLD_NEXT, "recvfrom");
	ssize_t received;

	if (!real_recvfrom)
		return -1;
	received = real_recvfrom(fd, buffer, length, flags, address, address_len);
	return guard_receive(fd, buffer, length, flags, received);
}

static int
fd_suppressed(int fd)
{
	struct request_state *state;
	int suppressed;

	lock_hooks();
	state = state_find(fd);
	suppressed = state && state->suppressed;
	unlock_hooks();
	return suppressed;
}

ssize_t
send(int fd, const void *buffer, size_t length, int flags)
{
	send_fn real_send = (send_fn)dlsym(RTLD_NEXT, "send");
	ssize_t sent;

	if (!real_send)
		return -1;
	if (fd_suppressed(fd))
		return (ssize_t)length;
	guard_response(fd, buffer, length);
	sent = real_send(fd, buffer, length, flags);
	return sent;
}

ssize_t
sendto(int fd, const void *buffer, size_t length, int flags,
	const struct sockaddr *address, socklen_t address_len)
{
	sendto_fn real_sendto = (sendto_fn)dlsym(RTLD_NEXT, "sendto");
	ssize_t sent;

	if (!real_sendto)
		return -1;
	if (fd_suppressed(fd))
		return (ssize_t)length;
	guard_response(fd, buffer, length);
	sent = real_sendto(fd, buffer, length, flags, address, address_len);
	return sent;
}

int
close(int fd)
{
	typedef int (*close_fn)(int);
	close_fn real_close = (close_fn)dlsym(RTLD_NEXT, "close");
	struct request_state *state;

	lock_hooks();
	state = state_find(fd);
	if (state && state->fd == fd)
		clear_state(state);
	unlock_hooks();
	return real_close ? real_close(fd) : -1;
}

static char *
read_key(const char *path)
{
	struct stat st;
	char *key;
	ssize_t n;
	size_t used = 0;
	int fd;

	fd = open(path, O_RDONLY | O_CLOEXEC);
	if (fd < 0)
		fail("cannot open systemd credential");
	if (fstat(fd, &st) != 0)
		fail("cannot inspect systemd credential");
	if (!S_ISREG(st.st_mode) || st.st_size < 1 || st.st_size > MAX_KEY + 2)
		fail("systemd credential must be one 1-4096 byte line");

	key = malloc((size_t)st.st_size + 1);
	if (!key)
		fail("out of memory");
	while (used < (size_t)st.st_size) {
		n = read(fd, key + used, (size_t)st.st_size - used);
		if (n == 0)
			break;
		if (n < 0) {
			if (errno == EINTR)
				continue;
			fail("cannot read systemd credential");
		}
		used += (size_t)n;
	}
	close(fd);
	if (memchr(key, '\0', used))
		fail("systemd credential contains a NUL byte");
	key[used] = '\0';
	while (used > 0 && (key[used - 1] == '\n' || key[used - 1] == '\r'))
		key[--used] = '\0';
	if (used == 0 || used > MAX_KEY || memchr(key, '\n', used) ||
	    memchr(key, '\r', used))
		fail("systemd credential must be one non-empty line");
	return key;
}

static int
injected_main(int argc, char **argv, char **envp)
{
	char **injected;
	char *key;
	const char *credential;
	int result;
	int i;

	credential = getenv("OF_SOLOIST_CREDENTIAL");
	if (!credential || !credential[0])
		fail("credential path is missing");
	key = read_key(credential);
	unsetenv("OF_SOLOIST_CREDENTIAL");
	for (i = 1; i < argc; i++) {
		if (strcmp(argv[i], "--api-key") == 0 ||
		    strncmp(argv[i], "--api-key=", 10) == 0 ||
		    strcmp(argv[i], "-k") == 0)
			fail("Soloist arguments already contain an API key");
	}

	injected = calloc((size_t)argc + 3, sizeof(*injected));
	if (!injected)
		fail("out of memory");
	injected[0] = argv[0];
	injected[1] = "--api-key";
	injected[2] = key;
	for (i = 1; i < argc; i++)
		injected[i + 2] = argv[i];

	result = real_main(argc + 2, injected, envp);
	memset(key, 0, strlen(key));
	free(key);
	free(injected);
	return result;
}

int
__libc_start_main(main_fn main, int argc, char **argv, void (*init)(void),
	void (*fini)(void), void (*rtld_fini)(void), void *stack_end)
{
	libc_start_main_fn next;

	next = (libc_start_main_fn)dlsym(RTLD_NEXT, "__libc_start_main");
	if (!next)
		fail("cannot resolve libc startup");
	real_main = main;
	return next(injected_main, argc, argv, init, fini, rtld_fini, stack_end);
}
