#pragma once
#include <cstdint>
class HandListen {
  bool armed_=false, held_=false;
  uint8_t far_=0, near_=0;
public:
  enum Event { None, Start, End };
  bool held() const { return held_; }
  void reset() { armed_=held_=false; far_=near_=0; }
  Event update(unsigned mm,bool busy,bool enabled) {
    if(!enabled){reset();return None;}
    const bool far=mm>=120 && mm<=3500, near=mm>=30 && mm<100;
    if(held_){
      if(!far){far_=0;return None;}
      if(++far_<3)return None;
      reset();return End;
    }
    if(busy){reset();return None;}
    if(far){near_=0;if(far_<3 && ++far_==3)armed_=true;return None;}
    far_=0;
    if(!near || !armed_){near_=0;return None;}
    if(++near_<3)return None;
    reset();
    held_=true;return Start;
  }
};

// Siri-like barge-in is permitted only when the USB host explicitly arms it.
constexpr bool blocksHandEntry(char phase, bool pairing) {
  return pairing || (phase != 'I' && phase != 'S' && phase != 'P');
}
