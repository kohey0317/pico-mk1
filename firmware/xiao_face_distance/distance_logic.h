#pragma once
#include <stdint.h>
constexpr unsigned mmFromEcho(unsigned us) { return (us * 343u) / 2000u; }
constexpr bool validMm(unsigned mm) { return mm >= 20 && mm <= 3500; }
constexpr bool eyeDigits(unsigned mm) { return validMm(mm) && mm < 100; }
class FaceMode {
  bool shown_ = false, candidate_ = false;
  unsigned count_ = 0;
public:
  bool update(unsigned mm) {
    const bool next = eyeDigits(mm);
    if (next == shown_) { count_ = 0; return shown_; }
    if (count_ == 0 || candidate_ != next) { candidate_ = next; count_ = 1; return shown_; }
    if (++count_ >= 2) { shown_ = next; count_ = 0; }
    return shown_;
  }
};

enum class PuzzledState { Clear, Holding, Resume };
class NearStability {
  bool holding_ = false;
  unsigned good_ = 0, missing_ = 0, previous_ = 0, lastClose_ = 0;
  static unsigned gap(unsigned a, unsigned b) { return a > b ? a - b : b - a; }
public:
  PuzzledState update(unsigned echo, unsigned mm) {
    const bool valid = validMm(mm);
    const bool under = echo != 0 && mm < 20;
    if (!holding_ && (under || (lastClose_ && (!valid || gap(mm,lastClose_) > 20)))) {
      holding_ = true; good_ = missing_ = previous_ = 0;
    }
    if (holding_) {
      if (!valid) {
        good_ = previous_ = 0;
        missing_ = under ? 0 : missing_ + 1;
        if (missing_ < 7) return PuzzledState::Holding;
        lastClose_ = 0;
      } else {
        missing_ = 0;
        good_ = good_ && gap(mm, previous_) <= 10 ? good_ + 1 : 1;
        previous_ = mm;
        if (good_ < 3) return PuzzledState::Holding;
        lastClose_ = mm <= 35 ? mm : 0;
      }
      holding_ = false;
      return PuzzledState::Resume;
    }
    lastClose_ = valid && mm <= 35 ? mm : 0;
    return PuzzledState::Clear;
  }
};
