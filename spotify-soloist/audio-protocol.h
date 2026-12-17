#ifndef OPENFRAME_SOLOIST_AUDIO_PROTOCOL_H
#define OPENFRAME_SOLOIST_AUDIO_PROTOCOL_H

#include <stdint.h>

#define OF_AUDIO_MAGIC 0x4f46414dU
#define OF_AUDIO_VERSION 1
#define OF_AUDIO_PACKET_MAX 131072

enum of_audio_type {
	OF_AUDIO_OPEN = 1,
	OF_AUDIO_PCM = 2,
	OF_AUDIO_DROP = 3,
	OF_AUDIO_PREPARE = 4,
	OF_AUDIO_ACK = 5,
	OF_AUDIO_ERROR = 6,
	OF_AUDIO_CLOSE = 7
};

struct of_audio_packet {
	uint32_t magic;
	uint8_t version;
	uint8_t type;
	uint8_t format;
	uint8_t channels;
	uint32_t rate;
	uint32_t frames;
	uint32_t length;
	int32_t error;
};

enum of_audio_format {
	OF_AUDIO_FLOAT_LE = 1,
	OF_AUDIO_FLOAT_BE = 2,
	OF_AUDIO_S16_LE = 3,
	OF_AUDIO_S16_BE = 4,
	OF_AUDIO_S32_LE = 5,
	OF_AUDIO_S32_BE = 6,
	OF_AUDIO_S24_LE = 7,
	OF_AUDIO_S24_BE = 8
};

#endif
