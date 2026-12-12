#pragma once
#include <stdint.h>
inline bool validBleFrame(uint8_t mode, uint8_t frame) {
  return (mode == 'I' || mode == 'L' || mode == 'T' || mode == 'S') &&
    frame <= 5 && (mode == 'S' || frame == 0);
}
