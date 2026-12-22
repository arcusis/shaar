// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import <IOBluetooth/IOBluetooth.h>
#include <objc/runtime.h>

#include <optional>

#include "base/test/task_environment.h"
#include "device/bluetooth/bluetooth_adapter_mac.h"
#include "device/bluetooth/shaar_bluetooth_io_gate.h"
#include "testing/gtest/include/gtest/gtest.h"

namespace shaar {
namespace {

using PermissionStatus = device::BluetoothAdapter::PermissionStatus;

id NoPairedDevices(id self, SEL command) {
  return @[];
}

// A page can create the Bluetooth adapter while it loads. macOS must ask for
// Bluetooth only once something uses the adapter. See issue 3983.
class ShaarBluetoothPermissionTest : public testing::Test {
 protected:
  void SetUp() override {
    // The call that makes macOS ask. No test may show a prompt.
    Method method = class_getClassMethod([IOBluetoothDevice class],
                                         @selector(pairedDevices));
    ASSERT_TRUE(method);
    original_ = method_setImplementation(method, (IMP)NoPairedDevices);
    SetAuthorization(PermissionStatus::kUndetermined);
  }

  void TearDown() override {
    task_environment_.RunUntilIdle();
    device::ShaarSetBluetoothGateForTesting(std::nullopt, std::nullopt);
    if (original_) {
      method_setImplementation(
          class_getClassMethod([IOBluetoothDevice class],
                               @selector(pairedDevices)),
          original_);
    }
  }

  void SetAuthorization(PermissionStatus status) {
    device::ShaarSetBluetoothGateForTesting(status,
                                            /*has_usage_description=*/true);
  }

  bool asked() { return device::ShaarBluetoothPromptWasTriggeredForTesting(); }

  base::test::TaskEnvironment task_environment_;
  IMP original_ = nullptr;
};

// What getAvailability(), getClientCapabilities() and a conditional passkey
// request do.
TEST_F(ShaarBluetoothPermissionTest, AskingWhetherBluetoothExistsDoesNotPrompt) {
  auto adapter = device::BluetoothAdapterMac::CreateAdapter();
  adapter->IsPresent();
  adapter->CanPower();
  adapter->IsPeripheralRoleSupported();
  adapter->GetOsPermissionStatus();
  EXPECT_FALSE(asked());
}

// What the device choosers do after a click.
TEST_F(ShaarBluetoothPermissionTest, ReadingThePowerStatePrompts) {
  auto adapter = device::BluetoothAdapterMac::CreateAdapter();
  EXPECT_FALSE(adapter->IsPowered());
  EXPECT_TRUE(asked());
}

TEST_F(ShaarBluetoothPermissionTest, ListingDevicesPrompts) {
  auto adapter = device::BluetoothAdapterMac::CreateAdapter();
  EXPECT_TRUE(adapter->GetDevices().empty());
  EXPECT_TRUE(asked());
}

TEST_F(ShaarBluetoothPermissionTest, AnAnsweredQuestionIsNotAskedAgain) {
  SetAuthorization(PermissionStatus::kDenied);
  auto adapter = device::BluetoothAdapterMac::CreateAdapter();
  EXPECT_FALSE(adapter->IsPowered());
  EXPECT_FALSE(asked());
}

}  // namespace
}  // namespace shaar
