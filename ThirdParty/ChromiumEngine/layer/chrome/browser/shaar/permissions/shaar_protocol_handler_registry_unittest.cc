// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "base/functional/bind.h"
#include "base/test/scoped_command_line.h"
#include "chrome/browser/custom_handlers/chrome_protocol_handler_registry_delegate.h"
#include "chrome/browser/custom_handlers/protocol_handler_registry_factory.h"
#include "chrome/test/base/testing_profile.h"
#include "components/custom_handlers/protocol_handler.h"
#include "components/custom_handlers/protocol_handler_registry.h"
#include "content/public/test/browser_task_environment.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "url/gurl.h"

namespace shaar::permissions {
namespace {

// Patch 0183: a handler the user allowed must keep working inside Shaar
// whatever the operating system's default app for that scheme is.
class ShaarProtocolHandlerRegistryTest : public testing::Test {
 protected:
  ShaarProtocolHandlerRegistryTest() {
    command_line_.GetProcessCommandLine()->AppendSwitch("shaar-embedder");
  }

  base::test::ScopedCommandLine command_line_;
  content::BrowserTaskEnvironment task_environment_;
};

TEST_F(ShaarProtocolHandlerRegistryTest, NeverRegistersWithTheOperatingSystem) {
  ChromeProtocolHandlerRegistryDelegate delegate;
  EXPECT_FALSE(delegate.ShouldRemoveHandlersNotInOS());

  bool answered = false;
  delegate.RegisterWithOSAsDefaultClient(
      "web+shaartest",
      base::BindOnce([](bool* answered, bool) { *answered = true; },
                     &answered));
  task_environment_.RunUntilIdle();
  EXPECT_FALSE(answered);
}

TEST_F(ShaarProtocolHandlerRegistryTest, AllowedHandlerTranslatesLinks) {
  TestingProfile profile;
  ProtocolHandlerRegistryFactory::GetInstance()->SetTestingFactoryAndUse(
      &profile, ProtocolHandlerRegistryFactory::GetDefaultFactory());
  custom_handlers::ProtocolHandlerRegistry* registry =
      ProtocolHandlerRegistryFactory::GetForBrowserContext(&profile);
  ASSERT_NE(registry, nullptr);

  registry->OnAcceptRegisterProtocolHandler(
      custom_handlers::ProtocolHandler::CreateProtocolHandler(
          "web+shaartest", GURL("https://handler.example.test/handled?u=%s")));
  task_environment_.RunUntilIdle();

  ASSERT_TRUE(registry->IsHandledProtocol("web+shaartest"));
  EXPECT_EQ(registry->Translate(GURL("web+shaartest:hello")),
            GURL("https://handler.example.test/handled?u="
                 "web%2Bshaartest%3Ahello"));
}

}  // namespace
}  // namespace shaar::permissions
