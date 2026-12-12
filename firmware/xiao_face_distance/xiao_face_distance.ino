#include <Arduino.h>
#include <Wire.h>
#include <Preferences.h>
#include <U8g2lib.h>
#include "distance_logic.h"
#include "gaze_logic.h"
#include "voice_watchdog.h"
#include "voice_gaze.h"
#include "hand_startle.h"
#include "sleep_logic.h"
#include "gesture_logic.h"
#include "mouth_protocol.h"
#include "ble_link.h"

constexpr uint8_t SENSOR_PIN = D2; // Yellow SIG wire on pin 2 of the Grove port marked 3 / 2.
U8G2_SSD1306_128X64_NONAME_F_HW_I2C oled(U8G2_R0, U8X8_PIN_NONE);
GazeState gaze;
SleepState rest;
HandListen handListen;
uint32_t gestureHeartbeat = 0;
bool gestureHost = false;
Preferences sleepPrefs;
bool sleepPrefsReady=false;
void reportSleepMode() {
  Serial.printf("SLEEP_MODE=%s\n", rest.demo() ? "DEMO_20S" : "NORMAL_3M");
}
void setSleepMode(uint32_t now, bool demo) {
  if (demo != rest.demo() && (!sleepPrefsReady || sleepPrefs.putBool("demo",demo) != 1)) {
    Serial.println("SLEEP_MODE=SAVE_ERROR"); return;
  }
  rest.begin(now,demo);
  reportSleepMode();
}
uint32_t lastSample = 0, lastFrame = 0;

char voiceMode='I';
HandStartle handStartle;
MouthProtocol mouth;
uint32_t voiceSince=0;
void setVoice(int c,uint32_t now) {
  if (c != voiceMode) { Serial.printf("TALK=%c\n",c); mouth.reset(); }
  if(c!='L') handStartle.clear();
  voiceMode=c;voiceSince=now;
}
void readVoice(uint32_t now) {
  static uint32_t lastBle=0; static bool fromBle=false;
  const auto msg=BleLink::command.exchange(0);
  if (msg) {
    lastBle=now;fromBle=true;
    const char mode=(msg>>8)&0xff;
    setVoice(mode,now);
    mouth.accept('0'+(msg&0xff),now,voiceMode);
  }
  if(fromBle && now-lastBle>1600) { fromBle=false; setVoice('I',now); }
  for (int i=0; i<16 && Serial.available(); ++i) {
    const int c=Serial.read();
    if(c=='?') { Serial.println("DESKROBOT=1"); Serial.println("GESTURE_CAP=2"); Serial.println("GESTURE_CAP=3"); Serial.println("GESTURE_CAP=4"); continue; }
    if(c=='G') { gestureHost=true; gestureHeartbeat=now; continue; }
    if(c=='X') { gestureHost=false; handListen.reset(); handStartle.clear(); continue; }
    if(c=='@') { reportSleepMode(); continue; }
    if(c=='D'||c=='N') { setSleepMode(now,c=='D'); continue; }
    if(fromBle) continue;
    if(c=='B') continue; // Older Mac apps may echo this later; the sensor already started the animation.
    if(c=='I'||c=='L'||c=='T'||c=='S'||c=='P') setVoice(c,now);
    else if (mouth.accept(c, now, voiceMode)) voiceSince=now;
  }
  if (voicePhaseExpired(voiceMode, now, voiceSince)) setVoice('I',now);
}
void drawPairing(uint32_t pin) {
  char code[7];
  snprintf(code,sizeof(code),"%06lu",static_cast<unsigned long>(pin));
  oled.clearBuffer();
  oled.setFont(u8g2_font_6x12_tf); oled.drawStr(8,14,BleLink::name);
  oled.setFont(u8g2_font_logisoso24_tn); oled.drawStr((128-oled.getStrWidth(code))/2,51,code);
  oled.sendBuffer();
}
unsigned readEchoUs() {
  pinMode(SENSOR_PIN, OUTPUT);
  digitalWrite(SENSOR_PIN, LOW);
  delayMicroseconds(3);
  digitalWrite(SENSOR_PIN, HIGH);
  delayMicroseconds(12);
  digitalWrite(SENSOR_PIN, LOW);
  pinMode(SENSOR_PIN, INPUT);
  return pulseIn(SENSOR_PIN, HIGH, 22000);
}

void drawNormalEyes(uint32_t now, bool allowNearLook = true) {
  if (now % 2960 >= 2800) {
    oled.drawBox(32, 24, 24, 4);
    oled.drawBox(72, 24, 24, 4);
  } else {
    oled.drawDisc(44, 26, 11);
    oled.drawDisc(84, 26, 11);
    oled.setDrawColor(0);
    const int dx = allowNearLook && gaze.near() ? 4 : 0;
    const int dy = allowNearLook && gaze.near() ? -4 : 0;
    oled.drawDisc(44 + dx, 26 + dy, 4);
    oled.drawDisc(84 + dx, 26 + dy, 4);
    oled.setDrawColor(1);
  }
}

void drawNormalSmile() {
  oled.drawCircle(64, 38, 10, U8G2_DRAW_LOWER_LEFT | U8G2_DRAW_LOWER_RIGHT);
  oled.drawCircle(64, 38, 11, U8G2_DRAW_LOWER_LEFT | U8G2_DRAW_LOWER_RIGHT);
}

void drawVoice(uint32_t now) {
  oled.clearBuffer();
  if (voiceMode=='P') {
    oled.drawDisc(44,27,11);
    oled.drawDisc(84,26,11);
    oled.setDrawColor(0);
    oled.drawDisc(44,29,4);
    oled.drawDisc(84,28,4);
    oled.setDrawColor(1);
    for (int x : {51,58,65}) oled.drawDisc(x,45,1);
    // 7x8 question mark, same footprint as the sleep Z.
    constexpr uint8_t rows[]={0b0011100,0b0100010,0b1000001,0b0000010,0b0001100,0b0001000,0b0000000,0b0001000};
    for (int y=0;y<8;++y) for (int x=0;x<7;++x) if(rows[y] & (1u<<(6-x))) oled.drawPixel(111+x,8+y);
    oled.sendBuffer();
    return;
  }
  if (voiceMode=='L'||voiceMode=='T') {
    const bool thinking=voiceMode=='T';
    const auto look=voiceLook(voiceMode, handListen.held());
    for (int cx : {44,84}) {
      oled.drawDisc(cx,26,11);
      oled.setDrawColor(0);
      // A single distance sensor cannot track direction. Reuse the right/up attention pose.
      oled.drawDisc(cx+look.dx,26+look.dy,4);
      oled.setDrawColor(1);
    }
    if (thinking) {
      const int dots=1+(now/320)%3;
      for (int i=0;i<dots;++i) oled.drawDisc(57+7*i,44,1);
    } else {
      oled.drawBox(59,43,11,2);
      const int pulse=(now/400)%2;
      for (int x : {27,101}) oled.drawVLine(x,25-pulse,3+2*pulse);
    }
    oled.sendBuffer();
    return;
  }
  drawNormalEyes(now);
  const auto frame = voiceMode == 'S' ? mouth.frame(now) : 0;
  if (frame == 5) {
    oled.drawBox(58, 43, 13, 2);
  } else if (frame >= 1 && frame <= 4) {
    constexpr uint8_t ry[] = {3, 5, 7, 8};
    const auto r = ry[frame - 1];
    oled.drawEllipse(64, 44, 7, r);
    oled.drawEllipse(64, 44, 6, r - 1);
  } else {
    drawNormalSmile();
  }
  oled.sendBuffer();
}

void drawFace(uint32_t now) {
  oled.clearBuffer();
  // While gesture capture is enabled, let the listening pose make the first sideways look.
  drawNormalEyes(now, !gestureHost);
  drawNormalSmile();
  oled.sendBuffer();
}

void drawSleepingFace(uint32_t now) {
  oled.clearBuffer();
  for (int cx : {44, 84}) {
    for (int dx=-9; dx<=9; ++dx) {
      const int y=28-(4*dx*dx+40)/81;
      oled.drawVLine(cx+dx,y,2);
    }
  }
  oled.drawBox(57,44,15,2);
  const auto phase=(rest.idleFor(now)-(rest.demo()?SleepState::demoMs:SleepState::normalMs))%3200;
  if (phase>=520 && phase<1630) {
    const int x=101+(phase-520)/275, y=18-(phase-520)/160;
    oled.drawHLine(x,y,7);
    oled.drawLine(x+6,y,x,y+7);
    oled.drawHLine(x,y+7,7);
  }
  oled.sendBuffer();
}

void drawStartledFace() {
  oled.clearBuffer();
  oled.drawDisc(44,24,12);
  oled.drawDisc(84,24,12);
  oled.setDrawColor(0);
  oled.drawDisc(44,23,3);
  oled.drawDisc(84,23,3);
  oled.setDrawColor(1);
  oled.drawEllipse(64,44,4,5);
  oled.sendBuffer();
}

void setup() {
  Serial.begin(115200);
  pinMode(SENSOR_PIN, INPUT);
  oled.setI2CAddress(0x3C * 2);
  oled.begin();
  oled.setBusClock(100000);
  drawFace(millis());
  BleLink::start();
  sleepPrefsReady=sleepPrefs.begin("sleep-mode",false);
  rest.begin(millis(),sleepPrefsReady && sleepPrefs.getBool("demo",false));
}

void loop() {
  uint32_t now = millis();
  readVoice(now);
  const auto pin = BleLink::pin.load();
  const bool conversation = voiceMode != 'I' || pin != 0;
  if (now - lastSample >= 80) {
    lastSample = now;
    const unsigned echoUs = readEchoUs();
    const unsigned mm = mmFromEcho(echoUs);
    gaze.update(mm, now);
    rest.update(now, gaze.near(), conversation);
    if (gestureHost && now - gestureHeartbeat >= 2200) gestureHost=false;
    switch (handListen.update(mm, blocksHandEntry(voiceMode,pin != 0), gestureHost && !pin)) {
      case HandListen::Start:
        handStartle.begin(now,voiceMode,handListen.held(),gestureHost);
        Serial.println("HAND_LISTEN=1");
        break;
      case HandListen::End: Serial.println("HAND_LISTEN=0"); break;
      default: break;
    }
    const char *mode = rest.sleeping() ? "sleep" : rest.startled() ? "wake" : gaze.near() ? "look_up_right" : "face";
    if (validMm(mm)) {
      const unsigned cm100000 = echoUs * 1715u;
      Serial.printf("ms=%lu echo_us=%u distance_cm=%u.%05u mode=%s\n", (unsigned long)now, echoUs, cm100000 / 100000u, cm100000 % 100000u, mode);
    } else {
      Serial.printf("ms=%lu echo_us=%u distance_cm=unavailable mode=%s\n", (unsigned long)now, echoUs, mode);
    }
  }
  rest.update(now, gaze.near(), conversation);
  if (now - lastFrame >= 36) {
    lastFrame = now;
    if (pin) drawPairing(pin-1);
    else if (handStartle.active(now,voiceMode,handListen.held(),gestureHost)) drawStartledFace();
    else if (voiceMode != 'I') drawVoice(now);
    else if (rest.sleeping()) drawSleepingFace(now);
    else if (rest.startled()) drawStartledFace();
    else drawFace(now);
  }
}
