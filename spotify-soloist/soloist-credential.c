#define _GNU_SOURCE

#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define MAX_KEY 4096

typedef int (*main_fn)(int, char **, char **);
typedef int (*libc_start_main_fn)(main_fn, int, char **, void (*)(void),
	void (*)(void), void (*)(void), void *);

static main_fn real_main;

static void
fail(const char *message)
{
	fprintf(stderr, "soloist-credential: %s\n", message);
	_exit(78);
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
