#define _GNU_SOURCE

#include "host_pcm.h"
#include "audio-protocol.h"

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

struct of_host_pcm {
	int fd;
	int nonblock;
	snd_pcm_state_t state;
	snd_pcm_format_t format;
	unsigned rate;
	unsigned channels;
	snd_pcm_uframes_t period;
	snd_pcm_uframes_t buffer;
	int64_t accepted;
	int64_t acknowledged;
};

struct of_host_hw_params {
	snd_pcm_format_t format;
	unsigned rate;
	unsigned channels;
	snd_pcm_uframes_t period;
	snd_pcm_uframes_t buffer;
};

struct of_host_sw_params {
	snd_pcm_uframes_t avail_min;
};

static uint8_t
wire_format(snd_pcm_format_t format)
{
	switch (format) {
	case SND_PCM_FORMAT_S16_LE: return OF_AUDIO_S16_LE;
	case SND_PCM_FORMAT_S16_BE: return OF_AUDIO_S16_BE;
	case SND_PCM_FORMAT_S32_LE: return OF_AUDIO_S32_LE;
	case SND_PCM_FORMAT_S32_BE: return OF_AUDIO_S32_BE;
	case SND_PCM_FORMAT_S24_LE: return OF_AUDIO_S24_LE;
	case SND_PCM_FORMAT_FLOAT_LE: return OF_AUDIO_FLOAT_LE;
	case SND_PCM_FORMAT_FLOAT_BE: return OF_AUDIO_FLOAT_BE;
	default: return 0;
	}
}

static size_t
frame_size(const snd_pcm_t *pcm)
{
	return (size_t)pcm->channels *
		((size_t)snd_pcm_format_physical_width(pcm->format) / 8);
}

static int
send_packet(snd_pcm_t *pcm, uint8_t type, const void *data, size_t length,
	uint32_t frames)
{
	unsigned char packet[sizeof(struct of_audio_packet) + OF_AUDIO_PACKET_MAX];
	struct of_audio_packet *header = (struct of_audio_packet *)packet;

	if (length > OF_AUDIO_PACKET_MAX)
		return -EMSGSIZE;
	memset(header, 0, sizeof(*header));
	header->magic = OF_AUDIO_MAGIC;
	header->version = OF_AUDIO_VERSION;
	header->type = type;
	header->format = wire_format(pcm->format);
	header->channels = (uint8_t)pcm->channels;
	header->rate = pcm->rate;
	header->frames = frames;
	header->length = (uint32_t)length;
	if (length)
		memcpy(packet + sizeof(*header), data, length);
	while (send(pcm->fd, packet, sizeof(*header) + length, MSG_NOSIGNAL) < 0) {
		if (errno == EINTR)
			continue;
		return -errno;
	}
	return 0;
}

static int
receive_packet(snd_pcm_t *pcm, struct of_audio_packet *response)
{
	ssize_t length;

	while ((length = recv(pcm->fd, response, sizeof(*response), 0)) < 0) {
		if (errno == EINTR)
			continue;
		return -errno;
	}
	if (length != (ssize_t)sizeof(*response) ||
	    response->magic != OF_AUDIO_MAGIC ||
	    response->version != OF_AUDIO_VERSION)
		return -EPROTO;
	if (response->type == OF_AUDIO_ACK) {
		pcm->acknowledged += (int64_t)response->frames;
		if (pcm->acknowledged > pcm->accepted)
			pcm->acknowledged = pcm->accepted;
		return 0;
	}
	return response->type == OF_AUDIO_ERROR && response->error ?
		response->error : -EIO;
}

static int
command(snd_pcm_t *pcm, uint8_t type)
{
	struct of_audio_packet response;
	int error = send_packet(pcm, type, NULL, 0, 0);

	if (error)
		return error;
	return receive_packet(pcm, &response);
}

static void
drain_acks(snd_pcm_t *pcm)
{
	struct of_audio_packet response;
	int flags = fcntl(pcm->fd, F_GETFL);
	ssize_t length;

	fcntl(pcm->fd, F_SETFL, flags | O_NONBLOCK);
	while ((length = recv(pcm->fd, &response, sizeof(response), 0)) ==
	    (ssize_t)sizeof(response)) {
		if (response.magic == OF_AUDIO_MAGIC &&
		    response.version == OF_AUDIO_VERSION &&
		    response.type == OF_AUDIO_ACK) {
			pcm->acknowledged += response.frames;
			if (pcm->acknowledged > pcm->accepted)
				pcm->acknowledged = pcm->accepted;
		}
	}
	fcntl(pcm->fd, F_SETFL, flags);
}

int
snd_pcm_open(snd_pcm_t **out, const char *name, snd_pcm_stream_t stream,
	int mode)
{
	struct sockaddr_un address;
	const char *path = getenv("OF_SOLOIST_AUDIO_SOCKET");
	snd_pcm_t *pcm;

	(void)name;
	(void)stream;
	(void)mode;
	if (!path || !path[0] ||
	    strlen(path) >= sizeof(address.sun_path))
		return -ENOENT;
	pcm = calloc(1, sizeof(*pcm));
	if (!pcm)
		return -ENOMEM;
	pcm->fd = socket(AF_UNIX, SOCK_SEQPACKET, 0);
	if (pcm->fd < 0) {
		free(pcm);
		return -errno;
	}
	memset(&address, 0, sizeof(address));
	address.sun_family = AF_UNIX;
	strcpy(address.sun_path, path);
	if (connect(pcm->fd, (struct sockaddr *)&address, sizeof(address)) != 0) {
		int error = -errno;

		close(pcm->fd);
		free(pcm);
		return error;
	}
	pcm->state = SND_PCM_STATE_SETUP;
	*out = pcm;
	return 0;
}

int
snd_pcm_close(snd_pcm_t *pcm)
{
	(void)send_packet(pcm, OF_AUDIO_CLOSE, NULL, 0, 0);
	close(pcm->fd);
	free(pcm);
	return 0;
}

int
snd_pcm_prepare(snd_pcm_t *pcm)
{
	int error = command(pcm, OF_AUDIO_PREPARE);

	if (!error)
		pcm->state = SND_PCM_STATE_PREPARED;
	return error;
}

int
snd_pcm_drop(snd_pcm_t *pcm)
{
	int error = command(pcm, OF_AUDIO_DROP);

	if (!error) {
		pcm->accepted = pcm->acknowledged = 0;
		pcm->state = SND_PCM_STATE_PREPARED;
	}
	return error;
}

int
snd_pcm_nonblock(snd_pcm_t *pcm, int nonblock)
{
	int flags = fcntl(pcm->fd, F_GETFL);

	if (flags < 0)
		return -errno;
	if (fcntl(pcm->fd, F_SETFL, nonblock ? flags | O_NONBLOCK :
	    flags & ~O_NONBLOCK) != 0)
		return -errno;
	pcm->nonblock = nonblock;
	return 0;
}

snd_pcm_sframes_t
snd_pcm_avail(snd_pcm_t *pcm)
{
	drain_acks(pcm);
	return pcm->accepted - pcm->acknowledged >=
		(snd_pcm_sframes_t)pcm->buffer ? 0 :
		(snd_pcm_sframes_t)pcm->period;
}

snd_pcm_sframes_t
snd_pcm_writei(snd_pcm_t *pcm, const void *buffer,
	snd_pcm_uframes_t frames)
{
	struct of_audio_packet response;
	size_t fs = frame_size(pcm);
	int error = send_packet(pcm, OF_AUDIO_PCM, buffer,
		(size_t)frames * fs, (uint32_t)frames);

	if (error)
		return (snd_pcm_sframes_t)error;
	pcm->accepted += (int64_t)frames;
	error = receive_packet(pcm, &response);
	if (error) {
		pcm->accepted -= (int64_t)frames;
		return (snd_pcm_sframes_t)error;
	}
	pcm->state = SND_PCM_STATE_RUNNING;
	return (snd_pcm_sframes_t)frames;
}

int
snd_pcm_delay(snd_pcm_t *pcm, snd_pcm_sframes_t *delay)
{
	int64_t outstanding;

	drain_acks(pcm);
	outstanding = pcm->accepted - pcm->acknowledged;
	*delay = outstanding > 0 ? (snd_pcm_sframes_t)outstanding : 0;
	return 0;
}

snd_pcm_state_t
snd_pcm_state(snd_pcm_t *pcm)
{
	return pcm->state;
}

const char *
snd_pcm_state_name(snd_pcm_state_t state)
{
	switch (state) {
	case SND_PCM_STATE_PREPARED: return "PREPARED";
	case SND_PCM_STATE_RUNNING: return "RUNNING";
	case SND_PCM_STATE_XRUN: return "XRUN";
	default: return "OPEN";
	}
}

int
snd_pcm_poll_descriptors_count(snd_pcm_t *pcm)
{
	(void)pcm;
	return 1;
}

int
snd_pcm_poll_descriptors(snd_pcm_t *pcm, struct pollfd *fds,
	unsigned int space)
{
	if (!pcm || !fds || space < 1)
		return -EINVAL;
	fds[0].fd = pcm->fd;
	fds[0].events = POLLIN | POLLOUT;
	fds[0].revents = 0;
	return 1;
}

int
snd_pcm_poll_descriptors_revents(snd_pcm_t *pcm, struct pollfd *fds,
	unsigned int nfds, unsigned short *revents)
{
	(void)pcm;
	if (!fds || !revents || nfds < 1)
		return -EINVAL;
	*revents = fds[0].revents;
	return 0;
}

int snd_pcm_hw_params_malloc(snd_pcm_hw_params_t **out)
{
	*out = calloc(1, sizeof(**out));
	return *out ? 0 : -ENOMEM;
}

void snd_pcm_hw_params_free(snd_pcm_hw_params_t *params) { free(params); }

int snd_pcm_hw_params_copy(snd_pcm_hw_params_t *dest,
	const snd_pcm_hw_params_t *src)
{
	*dest = *src;
	return 0;
}

int snd_pcm_hw_params_any(snd_pcm_t *pcm, snd_pcm_hw_params_t *params)
{
	(void)pcm;
	memset(params, 0, sizeof(*params));
	params->period = 4410;
	params->buffer = 17640;
	return 0;
}

int snd_pcm_hw_params_set_access(snd_pcm_t *pcm,
	snd_pcm_hw_params_t *params, snd_pcm_access_t access)
{
	(void)pcm;
	(void)params;
	return access == SND_PCM_ACCESS_RW_INTERLEAVED ? 0 : -EINVAL;
}

int snd_pcm_hw_params_set_format(snd_pcm_t *pcm,
	snd_pcm_hw_params_t *params, snd_pcm_format_t format)
{
	(void)pcm;
	params->format = format;
	return wire_format(format) ? 0 : -EINVAL;
}

int snd_pcm_hw_params_set_rate_resample(snd_pcm_t *pcm,
	snd_pcm_hw_params_t *params, unsigned int value)
{
	(void)pcm;
	(void)params;
	(void)value;
	return 0;
}

int snd_pcm_hw_params_set_rate(snd_pcm_t *pcm,
	snd_pcm_hw_params_t *params, unsigned int value, int dir)
{
	(void)pcm;
	(void)dir;
	params->rate = value;
	return 0;
}

int snd_pcm_hw_params_set_rate_near(snd_pcm_t *pcm,
	snd_pcm_hw_params_t *params, unsigned int *value, int *dir)
{
	return snd_pcm_hw_params_set_rate(pcm, params, *value, dir ? *dir : 0);
}

int snd_pcm_hw_params_set_channels(snd_pcm_t *pcm,
	snd_pcm_hw_params_t *params, unsigned int value)
{
	(void)pcm;
	params->channels = value;
	return value > 0 && value <= 8 ? 0 : -EINVAL;
}

int snd_pcm_hw_params_set_period_size_near(snd_pcm_t *pcm,
	snd_pcm_hw_params_t *params, snd_pcm_uframes_t *value, int *dir)
{
	(void)pcm;
	(void)dir;
	if (*value && *value <= OF_AUDIO_PACKET_MAX / 8)
		params->period = *value;
	*value = params->period;
	return 0;
}

int snd_pcm_hw_params_set_period_size_first(snd_pcm_t *pcm,
	snd_pcm_hw_params_t *params, snd_pcm_uframes_t *value, int *dir)
{
	(void)pcm;
	(void)dir;
	params->period = 4410;
	*value = params->period;
	return 0;
}

int snd_pcm_hw_params_test_buffer_size(snd_pcm_t *pcm,
	snd_pcm_hw_params_t *params, snd_pcm_uframes_t value)
{
	(void)pcm;
	(void)params;
	return value > 0 && value <= 262144 ? 0 : -EINVAL;
}

int snd_pcm_hw_params_set_period_size(snd_pcm_t *pcm,
	snd_pcm_hw_params_t *params, snd_pcm_uframes_t value, int dir)
{
	(void)pcm;
	(void)dir;
	params->period = value;
	return 0;
}

int snd_pcm_hw_params_set_buffer_size(snd_pcm_t *pcm,
	snd_pcm_hw_params_t *params, snd_pcm_uframes_t value, int dir)
{
	(void)pcm;
	(void)dir;
	params->buffer = value;
	return 0;
}

int snd_pcm_hw_params(snd_pcm_t *pcm, snd_pcm_hw_params_t *params)
{
	struct of_audio_packet response;
	int error;

	pcm->format = params->format;
	pcm->rate = params->rate;
	pcm->channels = params->channels;
	pcm->period = params->period;
	pcm->buffer = params->buffer;
	pcm->accepted = 0;
	pcm->acknowledged = 0;
	error = send_packet(pcm, OF_AUDIO_OPEN, NULL, 0, 0);
	if (!error)
		error = receive_packet(pcm, &response);
	if (!error)
		pcm->state = SND_PCM_STATE_SETUP;
	return error;
}

int snd_pcm_hw_params_get_period_size(const snd_pcm_hw_params_t *params,
	snd_pcm_uframes_t *value, int *dir)
{
	*value = params->period;
	if (dir)
		*dir = 0;
	return 0;
}

int snd_pcm_hw_params_get_buffer_size(const snd_pcm_hw_params_t *params,
	snd_pcm_uframes_t *value)
{
	*value = params->buffer;
	return 0;
}

int snd_pcm_sw_params_malloc(snd_pcm_sw_params_t **out)
{
	*out = calloc(1, sizeof(**out));
	return *out ? 0 : -ENOMEM;
}

void snd_pcm_sw_params_free(snd_pcm_sw_params_t *params) { free(params); }

int snd_pcm_sw_params_current(snd_pcm_t *pcm, snd_pcm_sw_params_t *params)
{
	(void)pcm;
	(void)params;
	return 0;
}

int snd_pcm_sw_params_set_avail_min(snd_pcm_t *pcm,
	snd_pcm_sw_params_t *params, snd_pcm_uframes_t value)
{
	(void)pcm;
	params->avail_min = value;
	return 0;
}

int snd_pcm_sw_params(snd_pcm_t *pcm, snd_pcm_sw_params_t *params)
{
	(void)pcm;
	(void)params;
	return 0;
}

int snd_pcm_format_physical_width(snd_pcm_format_t format)
{
	switch (format) {
	case SND_PCM_FORMAT_S16_LE:
	case SND_PCM_FORMAT_S16_BE:
		return 16;
	case SND_PCM_FORMAT_S24_LE:
		return 24;
	default:
		return 32;
	}
}

const char *snd_pcm_format_name(snd_pcm_format_t format)
{
	switch (format) {
	case SND_PCM_FORMAT_S16_LE: return "S16_LE";
	case SND_PCM_FORMAT_S16_BE: return "S16_BE";
	case SND_PCM_FORMAT_S24_LE: return "S24_LE";
	case SND_PCM_FORMAT_S32_LE: return "S32_LE";
	case SND_PCM_FORMAT_S32_BE: return "S32_BE";
	case SND_PCM_FORMAT_FLOAT_LE: return "FLOAT_LE";
	case SND_PCM_FORMAT_FLOAT_BE: return "FLOAT_BE";
	default: return "?";
	}
}

const char *
snd_strerror(int error)
{
	return strerror(error < 0 ? -error : error);
}

void snd_lib_error_set_handler(
	void (*handler)(const char *, int, const char *, int, const char *, ...))
{
	(void)handler;
}
