#pragma once
#include <cstdint>

class GazeState {
  bool near_ = false;
  uint8_t candidate_ = 0;
  uint32_t lastReliable_ = 0;
public:
  bool near() const { return near_; }
  void update(unsigned mm, uint32_t now) {
    if (mm < 30 || mm > 3500) {
      candidate_ = 0;
      // A too-close, missing, or out-of-range echo must not initiate a look.
      // If already looking, briefly retain it, then naturally face forward.
      if (near_ && now - lastReliable_ >= 560) near_ = false;
      return;
    }
    lastReliable_ = now;
    const bool change = near_ ? mm >= 120 : mm < 100;
    if (!change) { candidate_ = 0; return; }
    if (++candidate_ == 3) { near_ = !near_; candidate_ = 0; }
  }
};
