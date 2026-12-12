#pragma once

struct VoiceLook {
  int dx;
  int dy;
};

constexpr VoiceLook voiceLook(char phase, bool handHeld) {
  return phase == 'L' && handHeld ? VoiceLook{4, -4} : VoiceLook{0, 0};
}
