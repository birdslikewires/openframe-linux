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
#include <sys/uio.h>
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
typedef ssize_t (*read_fn)(int, void *, size_t);
typedef ssize_t (*readv_fn)(int, const struct iovec *, int);
typedef ssize_t (*write_fn)(int, const void *, size_t);
typedef ssize_t (*writev_fn)(int, const struct iovec *, int);
typedef ssize_t (*sendmsg_fn)(int, const struct msghdr *, int);
typedef ssize_t (*recvmsg_fn)(int, struct msghdr *, int);

struct request_state {
	int fd;
	int bypass;
	int suppressed;
	int get_info;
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
static int runtime_state_seen;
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
diagnostics_enabled(void)
{
	const char *value = getenv("APULSE_DIAG");

	return value && strcmp(value, "1") == 0;
}

static int
valid_runtime_user(const char *user, size_t length)
{
	size_t i;

	if (!length || length > MAX_USER - 1)
		return 0;
	for (i = 0; i < length; i++) {
		unsigned char c = (unsigned char)user[i];

		if (c < 0x21 || c == 0x7f)
			return 0;
	}
	return 1;
}

static void
close_without_hook(int fd)
{
	typedef int (*close_fn)(int);
	close_fn real_close = (close_fn)dlsym(RTLD_NEXT, "close");

	if (real_close)
		real_close(fd);
}

static int
read_runtime_user(char *user, size_t size)
{
	const char *path = getenv("OF_SOLOIST_LOGIN_STATE");
	struct stat st;
	char buffer[MAX_USER + 1];
	size_t used = 0;
	ssize_t n;
	int fd;

	if (!path || !path[0])
		return 0;
	fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
	if (fd < 0)
		return 0;
	if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) ||
	    st.st_size < 1 || st.st_size > MAX_USER) {
		close_without_hook(fd);
		return 0;
	}
	while (used < (size_t)st.st_size && used < sizeof(buffer) - 1) {
		n = read(fd, buffer + used, (size_t)st.st_size - used);
		if (n == 0)
			break;
		if (n < 0) {
			if (errno == EINTR)
				continue;
			close_without_hook(fd);
			return 0;
		}
		used += (size_t)n;
	}
	close_without_hook(fd);
	while (used > 0 && (buffer[used - 1] == '\n' ||
	    buffer[used - 1] == '\r'))
		used--;
	if (!valid_runtime_user(buffer, used))
		return 0;
	buffer[used] = '\0';
	if (used >= size)
		return 0;
	memcpy(user, buffer, used + 1);
	return 1;
}

static void
load_runtime_login_state(void)
{
	char user[MAX_USER];

	if (read_runtime_user(user, sizeof(user))) {
		runtime_state_seen = 1;
		strncpy(active_user, user, sizeof(active_user) - 1);
		active_user[sizeof(active_user) - 1] = '\0';
		active_state = LOGIN_ACCEPTED;
		pending_until_ms = 0;
	} else if (runtime_state_seen) {
		active_state = LOGIN_NONE;
		active_user[0] = '\0';
		pending_until_ms = 0;
	}
}

static void
clear_runtime_login_state(void)
{
	const char *path = getenv("OF_SOLOIST_LOGIN_STATE");

	if (path && path[0])
		(void)unlink(path);
	runtime_state_seen = 0;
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
request_get_info(struct request_state *state)
{
	char *headers_end = strstr(state->request, "\r\n\r\n");
	char *line_end = strstr(state->request, "\r\n");
	char *query = line_end ?
		memchr(state->request, '?', (size_t)(line_end - state->request)) :
		NULL;
	char *target_end = query ?
		memchr(query, ' ', (size_t)(line_end - query)) : NULL;
	char *body = headers_end ? headers_end + 4 : NULL;
	size_t body_len = body ? state->request_used -
		(size_t)(body - state->request) : 0;
	size_t query_len = query && target_end ?
		(size_t)(target_end - query - 1) : 0;
	char action[32];
	int content_length;
	int action_len;

	if (!headers_end || !line_end)
		return 0;
	content_length = parse_size(state->request, headers_end);
	if (content_length >= 0 && (size_t)content_length < body_len)
		body_len = (size_t)content_length;
	action_len = form_field(body, body_len, "action", action, sizeof(action));
	if (action_len < 0 && query)
		action_len = form_field(query + 1, query_len,
			"action", action, sizeof(action));
	return action_len >= 0 && strcmp(action, "getInfo") == 0;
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
		clear_runtime_login_state();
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

	load_runtime_login_state();
	state->get_info = request_get_info(state);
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

static const char *
json_active_user(const char *body, size_t body_length, size_t *value_length)
{
	const char *field = body;
	const char *end = body + body_length;
	static const char marker[] = "\"activeUser\"";

	while (field < end) {
		const char *colon;
		const char *quote;
		const char *value_end;

		field = memmem(field, (size_t)(end - field),
			marker, sizeof(marker) - 1);
		if (!field)
			return NULL;
		colon = field + sizeof(marker) - 1;
		while (colon < end && (*colon == ' ' || *colon == '\t' ||
		    *colon == '\r' || *colon == '\n'))
			colon++;
		if (colon >= end || *colon++ != ':') {
			field++;
			continue;
		}
		while (colon < end && (*colon == ' ' || *colon == '\t' ||
		    *colon == '\r' || *colon == '\n'))
			colon++;
		if (colon >= end || *colon != '"') {
			field++;
			continue;
		}
		quote = colon + 1;
		value_end = memchr(quote, '"', (size_t)(end - quote));
		if (!value_end)
			return NULL;
		*value_length = (size_t)(value_end - quote);
		return quote;
	}
	return NULL;
}

static size_t
json_escaped_length(const char *value)
{
	size_t length = 0;

	for (; *value; value++) {
		unsigned char c = (unsigned char)*value;

		length += c == '"' || c == '\\' || c < 0x20 ? 2 : 1;
	}
	return length;
}

static char *
json_escape(char *out, const char *value)
{
	for (; *value; value++) {
		unsigned char c = (unsigned char)*value;

		if (c == '"' || c == '\\')
			*out++ = '\\';
		*out++ = (char)c;
	}
	return out;
}

static const char *
find_content_length(const char *buffer, const char *headers_end,
	const char **length_end)
{
	const char *line = buffer;

	while (line < headers_end) {
		const char *end = memmem(line, (size_t)(headers_end + 2 - line),
			"\r\n", 2);

		if (!end)
			return NULL;
		if ((size_t)(end - line) >= 15 &&
		    strncasecmp(line, "Content-Length:", 15) == 0) {
			const char *start = line + 15;

			while (start < end &&
			    (*start == ' ' || *start == '\t'))
				start++;
			*length_end = end;
			return start;
		}
		line = end + 2;
	}
	return NULL;
}

static char *
prepare_get_info_response(int fd, const char *buffer, size_t length,
	size_t *prepared_length)
{
	const char *headers_end = memmem(buffer, length, "\r\n\r\n", 4);
	const char *content_length;
	const char *length_start;
	const char *length_end;
	const char *active;
	const char *body;
	char runtime_user[MAX_USER];
	char number[32];
	struct request_state *state;
	char *prepared;
	char *out;
	char *end;
	size_t active_length = 0;
	size_t body_length;
	size_t new_body_length;
	size_t old_length;
	size_t final_length;
	long parsed_length;
	int get_info;
	int corrected = 0;
	int runtime_available;

	*prepared_length = length;
	lock_hooks();
	state = state_find(fd);
	get_info = state && state->get_info;
	unlock_hooks();
	if (!get_info) {
		if (headers_end && diagnostics_enabled() &&
		    memmem(buffer, length, "\"activeUser\"", 12))
			fprintf(stderr,
				"soloist-credential: getInfo response ignored: "
				"request not tracked\n");
		return NULL;
	}
	if (!headers_end)
		return NULL;
	body = headers_end + 4;
	content_length = find_content_length(buffer, headers_end, &length_end);
	if (!content_length)
		return NULL;
	length_start = content_length;
	if ((size_t)(length_end - length_start) >= sizeof(number))
		return NULL;
	memcpy(number, length_start, (size_t)(length_end - length_start));
	number[length_end - length_start] = '\0';
	errno = 0;
	parsed_length = strtol(number, &end, 10);
	if (errno || parsed_length < 0 || !end || *end != '\0' ||
	    (size_t)parsed_length > MAX_RESPONSE)
		return NULL;
	old_length = (size_t)parsed_length;
	if (old_length != length - (size_t)(body - buffer))
		return NULL;
	body_length = old_length;
	active = json_active_user(body, body_length, &active_length);
	runtime_available = read_runtime_user(runtime_user, sizeof(runtime_user));
	if (active && active_length == 0 && runtime_available) {
		size_t escaped = json_escaped_length(runtime_user);
		size_t number_space = 32;

		new_body_length = body_length + escaped;
		final_length = length + escaped + number_space;
		prepared = malloc(final_length + 1);
		if (!prepared)
			return NULL;
		out = prepared;
		memcpy(out, buffer, (size_t)(length_start - buffer));
		out += length_start - buffer;
		out += snprintf(out, number_space, "%zu", new_body_length);
		memcpy(out, length_end, (size_t)((body) - length_end));
		out += body - length_end;
		memcpy(out, body, (size_t)(active - body));
		out += active - body;
		out = json_escape(out, runtime_user);
		memcpy(out, active, (size_t)(body + body_length - active));
		out += body + body_length - active;
		*out = '\0';
		*prepared_length = (size_t)(out - prepared);
		corrected = 1;
	} else {
		prepared = NULL;
	}
	if (diagnostics_enabled())
		fprintf(stderr,
			"soloist-credential: getInfo response activeUser=%s "
			"runtime-fill=%s status=complete\n",
			active ? (active_length ? "present" : "empty") : "missing",
			corrected ? "applied" : "not-applied");
	return prepared;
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

static int
fd_is_socket(int fd)
{
	int type;
	socklen_t length = sizeof(type);

	return getsockopt(fd, SOL_SOCKET, SO_TYPE, &type, &length) == 0;
}

ssize_t
read(int fd, void *buffer, size_t length)
{
	read_fn real_read = (read_fn)dlsym(RTLD_NEXT, "read");
	ssize_t received;

	if (!real_read)
		return -1;
	received = real_read(fd, buffer, length);
	return fd_is_socket(fd) ?
		guard_receive(fd, buffer, length, 0, received) : received;
}

ssize_t
readv(int fd, const struct iovec *vectors, int count)
{
	readv_fn real_readv = (readv_fn)dlsym(RTLD_NEXT, "readv");
	ssize_t received;
	size_t remaining;
	int i;

	if (!real_readv)
		return -1;
	received = real_readv(fd, vectors, count);
	if (received <= 0 || !fd_is_socket(fd))
		return received;
	remaining = (size_t)received;
	for (i = 0; i < count && remaining; i++) {
		size_t used = vectors[i].iov_len;

		if (used > remaining)
			used = remaining;
		if (guard_receive(fd, vectors[i].iov_base, used, 0,
		    (ssize_t)used) == 0)
			return 0;
		remaining -= used;
	}
	return received;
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

ssize_t
recvmsg(int fd, struct msghdr *message, int flags)
{
	recvmsg_fn real_recvmsg = (recvmsg_fn)dlsym(RTLD_NEXT, "recvmsg");
	ssize_t received;
	size_t remaining;
	int i;

	if (!real_recvmsg)
		return -1;
	received = real_recvmsg(fd, message, flags);
	if (received <= 0)
		return received;
	remaining = (size_t)received;
	for (i = 0; i < (int)message->msg_iovlen && remaining; i++) {
		size_t count = message->msg_iov[i].iov_len;

		if (count > remaining)
			count = remaining;
		if (guard_receive(fd, message->msg_iov[i].iov_base,
		    count, flags, (ssize_t)count) == 0)
			return 0;
		remaining -= count;
	}
	return received;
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
	char *prepared;
	size_t prepared_length;
	ssize_t sent;

	if (!real_send)
		return -1;
	if (fd_suppressed(fd))
		return (ssize_t)length;
	prepared = prepare_get_info_response(fd, buffer, length,
		&prepared_length);
	sent = real_send(fd, prepared ? prepared : buffer,
		prepared ? prepared_length : length, flags);
	if (prepared && sent == (ssize_t)prepared_length)
		sent = (ssize_t)length;
	else if (sent > 0 && !prepared)
		guard_response(fd, buffer, (size_t)sent);
	free(prepared);
	return sent;
}

ssize_t
sendto(int fd, const void *buffer, size_t length, int flags,
	const struct sockaddr *address, socklen_t address_len)
{
	sendto_fn real_sendto = (sendto_fn)dlsym(RTLD_NEXT, "sendto");
	char *prepared;
	size_t prepared_length;
	ssize_t sent;

	if (!real_sendto)
		return -1;
	if (fd_suppressed(fd))
		return (ssize_t)length;
	prepared = prepare_get_info_response(fd, buffer, length,
		&prepared_length);
	sent = real_sendto(fd, prepared ? prepared : buffer,
		prepared ? prepared_length : length, flags, address, address_len);
	if (prepared && sent == (ssize_t)prepared_length)
		sent = (ssize_t)length;
	else if (sent > 0 && !prepared)
		guard_response(fd, buffer, (size_t)sent);
	free(prepared);
	return sent;
}

ssize_t
write(int fd, const void *buffer, size_t length)
{
	write_fn real_write = (write_fn)dlsym(RTLD_NEXT, "write");
	char *prepared;
	size_t prepared_length;
	ssize_t sent;

	if (!real_write)
		return -1;
	if (fd_suppressed(fd))
		return (ssize_t)length;
	prepared = prepare_get_info_response(fd, buffer, length,
		&prepared_length);
	sent = real_write(fd, prepared ? prepared : buffer,
		prepared ? prepared_length : length);
	if (prepared && sent == (ssize_t)prepared_length)
		sent = (ssize_t)length;
	else if (sent > 0 && !prepared)
		guard_response(fd, buffer, (size_t)sent);
	free(prepared);
	return sent;
}

static char *
flatten_iov(const struct iovec *vectors, int count, size_t *length)
{
	char *flat;
	char *out;
	int i;

	*length = 0;
	for (i = 0; i < count; i++) {
		if (vectors[i].iov_len > MAX_RESPONSE - *length)
			return NULL;
		*length += vectors[i].iov_len;
	}
	flat = malloc(*length + 1);
	if (!flat)
		return NULL;
	out = flat;
	for (i = 0; i < count; i++) {
		memcpy(out, vectors[i].iov_base, vectors[i].iov_len);
		out += vectors[i].iov_len;
	}
	flat[*length] = '\0';
	return flat;
}

ssize_t
writev(int fd, const struct iovec *vectors, int count)
{
	writev_fn real_writev = (writev_fn)dlsym(RTLD_NEXT, "writev");
	char *flat;
	char *prepared;
	size_t length;
	size_t prepared_length;
	ssize_t sent;

	if (!real_writev)
		return -1;
	flat = flatten_iov(vectors, count, &length);
	prepared = flat ? prepare_get_info_response(fd, flat, length,
		&prepared_length) : NULL;
	if (prepared) {
		write_fn real_write = (write_fn)dlsym(RTLD_NEXT, "write");

		sent = real_write ? real_write(fd, prepared, prepared_length) : -1;
		if (sent == (ssize_t)prepared_length)
			sent = (ssize_t)length;
		free(prepared);
		free(flat);
		return sent;
	}
	sent = real_writev(fd, vectors, count);
	if (sent > 0 && flat)
		guard_response(fd, flat, (size_t)(sent < (ssize_t)length ?
			sent : (ssize_t)length));
	free(flat);
	return sent;
}

ssize_t
sendmsg(int fd, const struct msghdr *message, int flags)
{
	sendmsg_fn real_sendmsg = (sendmsg_fn)dlsym(RTLD_NEXT, "sendmsg");
	char *flat;
	char *prepared;
	size_t length;
	size_t prepared_length;
	ssize_t sent;

	if (!real_sendmsg)
		return -1;
	flat = flatten_iov(message->msg_iov, (int)message->msg_iovlen, &length);
	prepared = flat ? prepare_get_info_response(fd, flat, length,
		&prepared_length) : NULL;
	if (prepared) {
		struct iovec vector = { prepared, prepared_length };
		struct msghdr replacement = *message;

		replacement.msg_iov = &vector;
		replacement.msg_iovlen = 1;
		sent = real_sendmsg(fd, &replacement, flags);
		if (sent == (ssize_t)prepared_length)
			sent = (ssize_t)length;
		free(prepared);
		free(flat);
		return sent;
	}
	sent = real_sendmsg(fd, message, flags);
	if (sent > 0 && flat)
		guard_response(fd, flat, (size_t)(sent < (ssize_t)length ?
			sent : (ssize_t)length));
	free(flat);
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
