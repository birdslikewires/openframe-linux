#define _GNU_SOURCE

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

extern char **environ;

static int
read_key(char *key, size_t size)
{
	size_t used = 0;

	while (used < size - 1) {
		ssize_t n = read(STDIN_FILENO, key + used, size - 1 - used);
		if (n == 0)
			break;
		if (n < 0) {
			if (errno == EINTR)
				continue;
			return -1;
		}
		used += (size_t)n;
	}
	key[used] = '\0';
	while (used > 0 && (key[used - 1] == '\n' || key[used - 1] == '\r'))
		key[--used] = '\0';
	if (used == 0 || used > 4096 || memchr(key, '\n', used) ||
	    memchr(key, '\r', used))
		return -1;
	return 0;
}

int
main(int argc, char **argv)
{
	char key[4098];
	char **guest_argv;
	int i;

	if (argc < 2) {
		fprintf(stderr, "soloist-launcher: Soloist path is missing\n");
		return 2;
	}
	if (read_key(key, sizeof(key)) != 0) {
		fprintf(stderr,
			"soloist-launcher: API key input must be one non-empty line (at most 4096 bytes)\n");
		return 78;
	}
	close(STDIN_FILENO);
	unsetenv("API_KEY");

	guest_argv = calloc((size_t)argc + 2, sizeof(*guest_argv));
	if (!guest_argv) {
		fprintf(stderr, "soloist-launcher: out of memory\n");
		return 1;
	}
	guest_argv[0] = argv[1];
	guest_argv[1] = "--api-key";
	guest_argv[2] = key;
	for (i = 2; i < argc; i++)
		guest_argv[i + 1] = argv[i];
	guest_argv[argc + 1] = NULL;

	execve(argv[1], guest_argv, environ);
	fprintf(stderr, "soloist-launcher: cannot exec %s: %s\n",
		argv[1], strerror(errno));
	return 1;
}
