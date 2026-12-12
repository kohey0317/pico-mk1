#pragma once
#include <cstdint>
// A thinking model may stall the host briefly. Stop promptly on an explicit
// phase command as before, but don't flicker on a few missed heartbeats.
constexpr bool voicePhaseExpired(char phase,uint32_t now,uint32_t last){
  return phase!='I' && uint32_t(now-last)>(phase=='T'?12000u:3200u);
}
