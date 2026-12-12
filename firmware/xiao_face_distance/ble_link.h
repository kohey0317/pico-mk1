#pragma once
#include <atomic>
#include <BLEDevice.h>
#include <BLESecurity.h>
#include "ble_frame.h"

namespace BleLink {
constexpr char SERVICE[]="1dc35d95-f519-4d3d-aa10-d743e1d615b1";
constexpr char COMMAND[]="1dc35d95-f519-4d3d-aa10-d743e1d615b2";
std::atomic<uint32_t> command{0}, pin{0};
char name[20];
class Security: public BLESecurityCallbacks {
  void onPassKeyNotify(uint32_t code) override { pin.store(code+1); }
  bool onSecurityRequest() override { return true; }
#if defined(CONFIG_NIMBLE_ENABLED)
  void onAuthenticationComplete(ble_gap_conn_desc *) override { pin.store(0); }
#else
  void onAuthenticationComplete(esp_ble_auth_cmpl_t) override { pin.store(0); }
#endif
};
class Pair: public BLEServerCallbacks {
  void onDisconnect(BLEServer *) override {
    command.store(0);pin.store(0);BLEDevice::startAdvertising();
  }
};
class Commands: public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *c) override {
    const auto frame=c->getValue();
    if (frame.length()!=2) return;
    const uint8_t mode=frame[0],mouth=frame[1];
    if (!validBleFrame(mode,mouth)) return;
    command.store(0x10000u | (static_cast<uint32_t>(mode)<<8) | mouth);
    pin.store(0);
  }
};

void start() {
  snprintf(name,sizeof(name),"DeskRobot-%04X",static_cast<unsigned>((ESP.getEfuseMac()>>32)&0xFFFF));
  BLEDevice::init(name);
  BLEDevice::setSecurityCallbacks(new Security());
  BLESecurity::setAuthenticationMode(true,true,true);
  BLESecurity::setCapability(ESP_IO_CAP_OUT);
#if defined(CONFIG_BLUEDROID_ENABLED)
  BLESecurity::setEncryptionLevel(ESP_BLE_SEC_ENCRYPT_MITM);
#endif
  BLESecurity::setPassKey(true,BLESecurity::generateRandomPassKey());
  auto *server=BLEDevice::createServer();
  server->setCallbacks(new Pair());
  auto *svc=server->createService(SERVICE);
#if defined(CONFIG_NIMBLE_ENABLED)
  auto *cmd=svc->createCharacteristic(COMMAND,BLECharacteristic::PROPERTY_WRITE |
    BLECharacteristic::PROPERTY_WRITE_ENC | BLECharacteristic::PROPERTY_WRITE_AUTHEN);
#else
  auto *cmd=svc->createCharacteristic(COMMAND,BLECharacteristic::PROPERTY_WRITE);
  cmd->setAccessPermissions(ESP_GATT_PERM_WRITE_ENC_MITM);
#endif
  cmd->setCallbacks(new Commands());
  svc->start();
  auto *ad=BLEDevice::getAdvertising();
  ad->addServiceUUID(SERVICE);
  ad->setScanResponse(true);
  BLEDevice::startAdvertising();
}
}
