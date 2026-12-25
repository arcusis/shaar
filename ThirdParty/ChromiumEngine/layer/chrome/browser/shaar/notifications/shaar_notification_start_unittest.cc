// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include <memory>
#include <tuple>

#include "base/command_line.h"
#include "base/memory/raw_ptr.h"
#include "base/test/scoped_command_line.h"
#include "chrome/browser/notifications/mac/mac_notification_provider_factory.h"
#include "chrome/browser/notifications/mac/notification_dispatcher_mojo.h"
#include "chrome/services/mac_notifications/public/mojom/mac_notifications.mojom.h"
#include "content/public/test/browser_task_environment.h"
#include "mojo/public/cpp/bindings/remote.h"
#include "testing/gtest/include/gtest/gtest.h"

namespace shaar::notifications {
namespace {

// Counts how often the service starts. macOS asks for its permission then.
class CountingFactory final : public MacNotificationProviderFactory {
 public:
  explicit CountingFactory(int* starts)
      : MacNotificationProviderFactory(
            mac_notifications::NotificationStyle::kBanner),
        starts_(starts) {}

  mojo::Remote<mac_notifications::mojom::MacNotificationProvider>
  LaunchProvider() override {
    ++*starts_;
    mojo::Remote<mac_notifications::mojom::MacNotificationProvider> remote;
    std::ignore = remote.BindNewPipeAndPassReceiver();
    return remote;
  }

 private:
  const raw_ptr<int> starts_;
};

int StartsWithTheBrowser(bool embedder) {
  content::BrowserTaskEnvironment environment;
  base::test::ScopedCommandLine command_line;
  if (embedder) {
    command_line.GetProcessCommandLine()->AppendSwitch("shaar-embedder");
  }
  int starts = 0;
  NotificationDispatcherMojo dispatcher(
      std::make_unique<CountingFactory>(&starts));
  dispatcher.CloseAllNotifications();
  return starts;
}

TEST(ShaarNotificationStartTest, WaitsForTheFirstNotification) {
  EXPECT_EQ(StartsWithTheBrowser(/*embedder=*/true), 0);
  EXPECT_EQ(StartsWithTheBrowser(/*embedder=*/false), 1);
}

}  // namespace
}  // namespace shaar::notifications
