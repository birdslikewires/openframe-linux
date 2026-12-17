#define _GNU_SOURCE

#include "audio-protocol.h"

#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

struct host_audio {
	pid_t player;
	int input;
	unsigned rate;
	unsigned channels;
	unsigned format;
};

static const char *
aplay_format(unsigned format)
{
	switch (format) {
	case OF_AUDIO_FLOAT_LE: return "FLOAT_LE";
	case OF_AUDIO_FLOAT_BE: return "FLOAT_BE";
	case OF_AUDIO_S16_LE: return "S16_LE";
	case OF_AUDIO_S16_BE: return "S16_BE";
	case OF_AUDIO_S32_LE: return "S32_LE";
	case OF_AUDIO_S32_BE: return "S32_BE";
	case OF_AUDIO_S24_LE: return "S24_LE";
	case OF_AUDIO_S24_BE: return "S24_BE";
	default: return NULL;
	}
}

static void
stop_player(struct host_audio *audio, int force)
{
	int status;

	if (audio->input >= 0)
		close(audio->input);
	audio->input = -1;
	if (audio->player > 0) {
		if (force)
			kill(audio->player, SIGTERM);
		while (waitpid(audio->player, &status, 0) < 0 && errno == EINTR)
			;
	}
	audio->player = -1;
}

static int
start_player(struct host_audio *audio)
{
	int pipefd[2];
	char rate[32];
	char channels[16];
	const char *format = aplay_format(audio->format);
	const char *aplay = getenv("OF_SOLOIST_APLAY_BIN");

	if (!aplay || !aplay[0])
		aplay = "/usr/bin/aplay";
	if (!format || !audio->rate || !audio->channels)
		return -EINVAL;
	if (audio->player > 0)
		return 0;
	if (pipe(pipefd) != 0)
		return -errno;
	audio->player = fork();
	if (audio->player < 0) {
		int error = -errno;

		close(pipefd[0]);
		close(pipefd[1]);
		return error;
	}
	if (audio->player == 0) {
		snprintf(rate, sizeof(rate), "%u", audio->rate);
		snprintf(channels, sizeof(channels), "%u", audio->channels);
		dup2(pipefd[0], STDIN_FILENO);
		close(pipefd[0]);
		close(pipefd[1]);
		execl(aplay, "aplay", "-q", "-D", "default",
			"-t", "raw", "-f", format, "-r", rate, "-c", channels,
			"-", (char *)NULL);
		_exit(127);
	}
	close(pipefd[0]);
	audio->input = pipefd[1];
	fprintf(stderr,
		"soloist-audio-host: started pid=%ld format=%s rate=%u channels=%u\n",
		(long)audio->player, format, audio->rate, audio->channels);
	return 0;
}

static int
send_ack(int client, uint8_t type, uint32_t frames, int error)
{
	struct of_audio_packet response = {
		.magic = OF_AUDIO_MAGIC,
		.version = OF_AUDIO_VERSION,
		.type = type,
		.frames = frames,
		.error = error
	};

	return send(client, &response, sizeof(response), MSG_NOSIGNAL) ==
		(ssize_t)sizeof(response) ? 0 : -errno;
}

static int
write_player(int fd, const unsigned char *buffer, size_t length)
{
	size_t used = 0;

	while (used < length) {
		ssize_t n = write(fd, buffer + used, length - used);

		if (n > 0) {
			used += (size_t)n;
			continue;
		}
		if (n < 0 && errno == EINTR)
			continue;
		return -errno;
	}
	return 0;
}

static void
serve_client(int client)
{
	unsigned char buffer[sizeof(struct of_audio_packet) + OF_AUDIO_PACKET_MAX];
	struct host_audio audio = { -1, -1, 0, 0, 0 };

	for (;;) {
		struct of_audio_packet *packet = (struct of_audio_packet *)buffer;
		ssize_t received = recv(client, buffer, sizeof(buffer), 0);
		int error = 0;

		if (received == 0)
			break;
		if (received < 0) {
			if (errno == EINTR)
				continue;
			break;
		}
		if ((size_t)received < sizeof(*packet) ||
		    packet->magic != OF_AUDIO_MAGIC ||
		    packet->version != OF_AUDIO_VERSION) {
			send_ack(client, OF_AUDIO_ERROR, 0, -EPROTO);
			continue;
		}
		packet->length > OF_AUDIO_PACKET_MAX ||
			(size_t)received != sizeof(*packet) + packet->length ?
			(error = -EMSGSIZE) : (error = 0);
		if (error) {
			send_ack(client, OF_AUDIO_ERROR, 0, error);
			continue;
		}
		switch (packet->type) {
		case OF_AUDIO_OPEN:
			audio.rate = packet->rate;
			audio.channels = packet->channels;
			audio.format = packet->format;
			stop_player(&audio, 1);
			error = start_player(&audio);
			break;
		case OF_AUDIO_PREPARE:
			error = start_player(&audio);
			break;
		case OF_AUDIO_DROP:
			stop_player(&audio, 1);
			break;
		case OF_AUDIO_PCM:
			if (audio.input < 0)
				error = start_player(&audio);
			if (!error)
				error = write_player(audio.input,
					buffer + sizeof(*packet), packet->length);
			break;
		case OF_AUDIO_CLOSE:
			stop_player(&audio, 0);
			return;
		default:
			error = -ENOTSUP;
			break;
		}
		if (error) {
			fprintf(stderr, "soloist-audio-host: operation failed: %d\n",
				-error);
			stop_player(&audio, 1);
		}
		if (send_ack(client, error ? OF_AUDIO_ERROR : OF_AUDIO_ACK,
		    packet->frames, error) != 0)
			break;
	}
	stop_player(&audio, 1);
}

int
main(int argc, char **argv)
{
	struct sockaddr_un address;
	int listener;
	const char *path;

	if (argc != 2 || argv[1][0] != '/') {
		fprintf(stderr, "usage: soloist-audio-host /run/.../audio.sock\n");
		return 78;
	}
	path = argv[1];
	if (strlen(path) >= sizeof(address.sun_path)) {
		fprintf(stderr, "soloist-audio-host: socket path is too long\n");
		return 78;
	}
	unlink(path);
	listener = socket(AF_UNIX, SOCK_SEQPACKET, 0);
	if (listener < 0) {
		perror("soloist-audio-host: socket");
		return 1;
	}
	umask(0077);
	memset(&address, 0, sizeof(address));
	address.sun_family = AF_UNIX;
	strcpy(address.sun_path, path);
	if (bind(listener, (struct sockaddr *)&address, sizeof(address)) != 0 ||
	    listen(listener, 1) != 0) {
		perror("soloist-audio-host: listen");
		close(listener);
		return 1;
	}
	signal(SIGPIPE, SIG_IGN);
	fprintf(stderr, "soloist-audio-host: listening on %s\n", path);
	while (1) {
		int client = accept(listener, NULL, NULL);

		if (client < 0) {
			if (errno == EINTR)
				continue;
			perror("soloist-audio-host: accept");
			break;
		}
		serve_client(client);
		close(client);
	}
	close(listener);
	unlink(path);
	return 1;
}
