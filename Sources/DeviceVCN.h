#pragma once
#include <CoreVideo/CoreVideo.h>
typedef struct ABVideoDecoder ABVideoDecoder;
ABVideoDecoder *ABVideoOpen(int width, int height, const uint8_t *avcc, size_t length);
void ABVideoClose(ABVideoDecoder *decoder);
int ABVideoDecode(ABVideoDecoder *decoder, const uint8_t *data, size_t length, bool key, CVPixelBufferRef buffer);
