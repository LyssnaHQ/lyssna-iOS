#ifndef LYSSNA_ROMANIZATION_H
#define LYSSNA_ROMANIZATION_H

#include <stddef.h>
#include <stdint.h>

uint8_t *lyssna_romanize(const uint8_t *input, size_t length, size_t *output_length);
void lyssna_romanization_free(uint8_t *output, size_t length);

#endif
