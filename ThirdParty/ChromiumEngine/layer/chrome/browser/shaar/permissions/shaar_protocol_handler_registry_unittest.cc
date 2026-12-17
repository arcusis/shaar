// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "base/functional/bind.h"
#include "base/test/scoped_command_line.h"
#include "base/values.h"
#include "chrome/browser/custom_handlers/chrome_protocol_handler_registry_delegate.h"
#include "chrome/browser/custom_handlers/protocol_handler_registry_factory.h"
#include "chrome/test/base/testing_profile.h"
#include "components/custom_handlers/pref_names.h"
#include "components/custom_handlers/protocol_handler.h"
#include "components/custom_handlers/protocol_handler_registry.h"
#include "components/prefs/pref_service.h"
#include "content/public/test/browser_task_environment.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "url/gurl.h"

namespace shaar::permissions {
namespace {

custom_handlers::ProtocolHandler Handler(const std::string& scheme,
                                         const std::string& host) {
  return custom_handlers::ProtocolHandler::CreateProtocolHandler(
      scheme, GURL("https://" + host + "/handled?u=%s"));
}

base::DictValue Saved(const custom_handlers::ProtocolHandler& handler,
                      bool is_default) {
  base::DictValue encoded = handler.Encode();
  if (is_default) {
    encoded.Set("default", true);
  }
  return encoded;
}

custom_handlers::ProtocolHandlerRegistry* LoadRegistry(TestingProfile* profile) {
  ProtocolHandlerRegistryFactory::GetInstance()->SetTestingFactoryAndUse(
      profile, ProtocolHandlerRegistryFactory::GetDefaultFactory());
  return ProtocolHandlerRegistryFactory::GetForBrowserContext(profile);
}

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
  custom_handlers::ProtocolHandlerRegistry* registry = LoadRegistry(&profile);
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

// Profiles that hit #3898 on an older build kept the allowed handler but lost
// its default flag. Loading the registry makes it the default again.
TEST_F(ShaarProtocolHandlerRegistryTest, HandlerSavedWithoutDefaultIsUsedAgain) {
  TestingProfile profile;
  base::ListValue saved;
  saved.Append(Saved(Handler("web+shaartest", "handler.example.test"),
                     /*is_default=*/false));
  profile.GetPrefs()->SetList(custom_handlers::prefs::kRegisteredProtocolHandlers,
                              std::move(saved));

  custom_handlers::ProtocolHandlerRegistry* registry = LoadRegistry(&profile);
  ASSERT_NE(registry, nullptr);
  task_environment_.RunUntilIdle();

  ASSERT_TRUE(registry->IsHandledProtocol("web+shaartest"));
  EXPECT_EQ(registry->Translate(GURL("web+shaartest:hello")),
            GURL("https://handler.example.test/handled?u="
                 "web%2Bshaartest%3Ahello"));
  const base::ListValue& stored = profile.GetPrefs()->GetList(
      custom_handlers::prefs::kRegisteredProtocolHandlers);
  ASSERT_EQ(stored.size(), 1u);
  EXPECT_EQ(stored[0].GetDict().FindBool("default"), true);
}

// Restoring only fills a missing default; it never replaces the user's choice.
TEST_F(ShaarProtocolHandlerRegistryTest, RestoringKeepsAnExistingDefault) {
  TestingProfile profile;
  base::ListValue saved;
  saved.Append(Saved(Handler("web+shaartest", "other.example.test"),
                     /*is_default=*/false));
  saved.Append(Saved(Handler("web+shaartest", "chosen.example.test"),
                     /*is_default=*/true));
  profile.GetPrefs()->SetList(custom_handlers::prefs::kRegisteredProtocolHandlers,
                              std::move(saved));

  custom_handlers::ProtocolHandlerRegistry* registry = LoadRegistry(&profile);
  ASSERT_NE(registry, nullptr);
  task_environment_.RunUntilIdle();

  EXPECT_EQ(registry->GetHandlerFor("web+shaartest").url().host(),
            "chosen.example.test");
}

}  // namespace
}  // namespace shaar::permissions
