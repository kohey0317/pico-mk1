#pragma once
#include <cstdint>
class SleepState {
  uint32_t lastActivity_ = 0, wokeAt_ = 0;
  bool sleeping_ = false, startled_ = false, demo_ = false;
public:
  static constexpr uint32_t normalMs=180000, demoMs=20000, surpriseMs=460;
  void begin(uint32_t now, bool demo=false) {
    demo_=demo; lastActivity_=now; sleeping_=startled_=false;
  }
  void update(uint32_t now, bool hand, bool voice) {
    if (startled_ && now - wokeAt_ >= surpriseMs) startled_=false;
    if (hand || voice) {
      if (sleeping_ && hand && !voice) { wokeAt_=now; startled_=true; }
      if (voice) startled_=false;
      sleeping_=false; lastActivity_=now;
    } else if (now - lastActivity_ >= (demo_ ? demoMs : normalMs)) {
      sleeping_=true; startled_=false;
    }
  }
  bool sleeping() const { return sleeping_; }
  bool startled() const { return startled_; }
  bool demo() const { return demo_; }
  uint32_t idleFor(uint32_t now) const { return now-lastActivity_; }
};
