#pragma once
#include <cstdint>
class HandStartle {
  bool pending_=false;
  uint32_t at_=0;
public:
  static constexpr uint32_t ms=500;
  void clear(){pending_=false;}
  void begin(uint32_t now,char phase,bool held,bool host){
    if(phase=='S' && held && host && !pending_){ pending_=true; at_=now; }
  }
  bool active(uint32_t now,char phase,bool held,bool host){
    if((phase!='S' && phase!='L') || !held || !host || uint32_t(now-at_)>=ms) clear();
    return pending_;
  }
};
