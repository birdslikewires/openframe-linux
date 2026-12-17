#pragma once

#include <poll.h>
#include <stddef.h>
#include <stdint.h>

#define ESTRPIPE 86

typedef long snd_pcm_sframes_t;
typedef unsigned long snd_pcm_uframes_t;

typedef struct of_host_pcm snd_pcm_t;
typedef struct of_host_hw_params snd_pcm_hw_params_t;
typedef struct of_host_sw_params snd_pcm_sw_params_t;

typedef enum {
	SND_PCM_STATE_OPEN,
	SND_PCM_STATE_SETUP,
	SND_PCM_STATE_PREPARED,
	SND_PCM_STATE_RUNNING,
	SND_PCM_STATE_XRUN
} snd_pcm_state_t;

typedef enum {
	SND_PCM_STREAM_PLAYBACK = 0
} snd_pcm_stream_t;

typedef enum {
	SND_PCM_ACCESS_RW_INTERLEAVED = 3
} snd_pcm_access_t;

typedef enum {
	SND_PCM_FORMAT_S16_LE = 2,
	SND_PCM_FORMAT_S16_BE = 3,
	SND_PCM_FORMAT_S32_LE = 10,
	SND_PCM_FORMAT_S32_BE = 11,
	SND_PCM_FORMAT_FLOAT_LE = 14,
	SND_PCM_FORMAT_FLOAT_BE = 15,
	SND_PCM_FORMAT_S24_LE = 6
} snd_pcm_format_t;

int snd_pcm_open(snd_pcm_t **pcm, const char *name, snd_pcm_stream_t stream,
	int mode);
int snd_pcm_close(snd_pcm_t *pcm);
int snd_pcm_prepare(snd_pcm_t *pcm);
int snd_pcm_drop(snd_pcm_t *pcm);
int snd_pcm_nonblock(snd_pcm_t *pcm, int nonblock);
snd_pcm_sframes_t snd_pcm_avail(snd_pcm_t *pcm);
snd_pcm_sframes_t snd_pcm_writei(snd_pcm_t *pcm, const void *buffer,
	snd_pcm_uframes_t frames);
int snd_pcm_delay(snd_pcm_t *pcm, snd_pcm_sframes_t *delay);
snd_pcm_state_t snd_pcm_state(snd_pcm_t *pcm);
const char *snd_pcm_state_name(snd_pcm_state_t state);
int snd_pcm_poll_descriptors_count(snd_pcm_t *pcm);
int snd_pcm_poll_descriptors(snd_pcm_t *pcm, struct pollfd *fds,
	unsigned int space);
int snd_pcm_poll_descriptors_revents(snd_pcm_t *pcm, struct pollfd *fds,
	unsigned int nfds, unsigned short *revents);

int snd_pcm_hw_params_malloc(snd_pcm_hw_params_t **params);
void snd_pcm_hw_params_free(snd_pcm_hw_params_t *params);
int snd_pcm_hw_params_copy(snd_pcm_hw_params_t *dest,
	const snd_pcm_hw_params_t *src);
int snd_pcm_hw_params_any(snd_pcm_t *pcm, snd_pcm_hw_params_t *params);
int snd_pcm_hw_params_set_access(snd_pcm_t *pcm, snd_pcm_hw_params_t *params,
	snd_pcm_access_t access);
int snd_pcm_hw_params_set_format(snd_pcm_t *pcm, snd_pcm_hw_params_t *params,
	snd_pcm_format_t format);
int snd_pcm_hw_params_set_rate_resample(snd_pcm_t *pcm,
	snd_pcm_hw_params_t *params, unsigned int value);
int snd_pcm_hw_params_set_rate(snd_pcm_t *pcm, snd_pcm_hw_params_t *params,
	unsigned int value, int dir);
int snd_pcm_hw_params_set_rate_near(snd_pcm_t *pcm,
	snd_pcm_hw_params_t *params, unsigned int *value, int *dir);
int snd_pcm_hw_params_set_channels(snd_pcm_t *pcm,
	snd_pcm_hw_params_t *params, unsigned int value);
int snd_pcm_hw_params_set_period_size_near(snd_pcm_t *pcm,
	snd_pcm_hw_params_t *params, snd_pcm_uframes_t *value, int *dir);
int snd_pcm_hw_params_set_period_size_first(snd_pcm_t *pcm,
	snd_pcm_hw_params_t *params, snd_pcm_uframes_t *value, int *dir);
int snd_pcm_hw_params_test_buffer_size(snd_pcm_t *pcm,
	snd_pcm_hw_params_t *params, snd_pcm_uframes_t value);
int snd_pcm_hw_params_set_period_size(snd_pcm_t *pcm,
	snd_pcm_hw_params_t *params, snd_pcm_uframes_t value, int dir);
int snd_pcm_hw_params_set_buffer_size(snd_pcm_t *pcm,
	snd_pcm_hw_params_t *params, snd_pcm_uframes_t value, int dir);
int snd_pcm_hw_params(snd_pcm_t *pcm, snd_pcm_hw_params_t *params);
int snd_pcm_hw_params_get_period_size(const snd_pcm_hw_params_t *params,
	snd_pcm_uframes_t *value, int *dir);
int snd_pcm_hw_params_get_buffer_size(const snd_pcm_hw_params_t *params,
	snd_pcm_uframes_t *value);

int snd_pcm_sw_params_malloc(snd_pcm_sw_params_t **params);
void snd_pcm_sw_params_free(snd_pcm_sw_params_t *params);
int snd_pcm_sw_params_current(snd_pcm_t *pcm, snd_pcm_sw_params_t *params);
int snd_pcm_sw_params_set_avail_min(snd_pcm_t *pcm,
	snd_pcm_sw_params_t *params, snd_pcm_uframes_t value);
int snd_pcm_sw_params(snd_pcm_t *pcm, snd_pcm_sw_params_t *params);

int snd_pcm_format_physical_width(snd_pcm_format_t format);
const char *snd_pcm_format_name(snd_pcm_format_t format);
const char *snd_strerror(int error);
void snd_lib_error_set_handler(
	void (*handler)(const char *, int, const char *, int, const char *, ...));
