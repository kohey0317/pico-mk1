#pragma once
#include <stdint.h>

class MouthProtocol {
  uint32_t updated_ = 0;
  uint8_t frame_ = 0;
public:
  bool accept(int byte, uint32_t now, char mode) {
    if (mode != 'S' || byte < '0' || byte > '5') return false;
    frame_ = static_cast<uint8_t>(byte - '0');
    updated_ = now;
    return true;
  }
  uint8_t frame(uint32_t now) const { return now - updated_ < 280 ? frame_ : 0; }
  void reset() { frame_ = 0; }
};
