// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/media/shaar_system_capture_picker.h"

#include <memory>
#include <utility>

#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/task/bind_post_task.h"
#include "base/task/single_thread_task_runner.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "content/public/browser/browser_thread.h"
#include "content/public/browser/desktop_capture.h"
#include "third_party/webrtc/modules/desktop_capture/desktop_capturer.h"

namespace shaar::desktop_capture {
namespace {

using content::DesktopMediaID;

// macOS may never answer, and the picker must not stay taken for ever.
constexpr base::TimeDelta kLongestChoice = base::Minutes(5);

// Chromium's picker lives on the IO thread and answers there.
void OpenOnIO(DesktopMediaID::Type type,
              base::OnceCallback<void(DesktopMediaID::Id)> created,
              base::OnceCallback<void(DesktopMediaID::Id)> chosen,
              base::OnceClosure ended) {
  auto ui = content::GetUIThreadTaskRunner({});
  auto [cancelled, failed] = base::SplitOnceCallback(std::move(ended));
  auto source_chosen = base::BindOnce(
      [](base::OnceCallback<void(DesktopMediaID::Id)> chosen,
         webrtc::DesktopCapturer::Source source) {
        std::move(chosen).Run(source.id);
      },
      std::move(chosen));
  content::GetIOThreadTaskRunner({})->PostTask(
      FROM_HERE,
      base::BindOnce(&content::desktop_capture::OpenNativeScreenCapturePicker,
                     type, base::BindPostTask(ui, std::move(created)),
                     base::BindPostTask(ui, std::move(source_chosen)),
                     base::BindPostTask(ui, std::move(cancelled)),
                     base::BindPostTask(ui, std::move(failed))));
}

void CloseOnIO(DesktopMediaID choice) {
  content::GetIOThreadTaskRunner({})->PostTask(
      FROM_HERE,
      base::BindOnce(&content::desktop_capture::CloseNativeScreenCapturePicker,
                     choice));
}

SystemPickerBackend RealBackend() {
  return {base::BindRepeating(&OpenOnIO), base::BindRepeating(&CloseOnIO)};
}

SystemPickerBackend& CurrentBackend() {
  static base::NoDestructor<SystemPickerBackend> backend(RealBackend());
  return *backend;
}

// The one open picker, from its request to the answer of macOS.
class OpenPicker {
 public:
  OpenPicker(DesktopMediaID::Type type, SystemChoice done)
      : type_(type), done_(std::move(done)) {}

  void Start() {
    limit_.Start(FROM_HERE, kLongestChoice, this, &OpenPicker::OnEnded);
    auto weak = weak_factory_.GetWeakPtr();
    CurrentBackend().open.Run(type_,
                              base::BindOnce(&OpenPicker::OnCreated, weak),
                              base::BindOnce(&OpenPicker::OnChosen, weak),
                              base::BindOnce(&OpenPicker::OnEnded, weak));
  }

 private:
  void OnCreated(DesktopMediaID::Id id) { created_ = id; }
  void OnChosen(DesktopMediaID::Id id);
  void OnEnded();

  DesktopMediaID Choice(DesktopMediaID::Id id) const {
    DesktopMediaID choice(type_, id);
    choice.id_type = DesktopMediaID::IdType::kNativePickerSession;
    return choice;
  }

  const DesktopMediaID::Type type_;
  SystemChoice done_;
  std::optional<DesktopMediaID::Id> created_;
  base::OneShotTimer limit_;
  base::WeakPtrFactory<OpenPicker> weak_factory_{this};
};

std::unique_ptr<OpenPicker>& TheOpenPicker() {
  static base::NoDestructor<std::unique_ptr<OpenPicker>> picker;
  return *picker;
}

void OpenPicker::OnChosen(DesktopMediaID::Id id) {
  const auto self = std::move(TheOpenPicker());
  if (done_.IsCancelled())
    ReleaseSystemChoice(Choice(id));
  else
    std::move(done_).Run(Choice(id));
}

void OpenPicker::OnEnded() {
  const auto self = std::move(TheOpenPicker());
  if (created_)
    ReleaseSystemChoice(Choice(*created_));
  if (!done_.IsCancelled())
    std::move(done_).Run(std::nullopt);
}

}  // namespace

bool OpenSystemPicker(DesktopMediaID::Type type, SystemChoice done) {
  if (TheOpenPicker())
    return false;
  TheOpenPicker() = std::make_unique<OpenPicker>(type, std::move(done));
  TheOpenPicker()->Start();
  return true;
}

void ReleaseSystemChoice(const DesktopMediaID& choice) {
  CurrentBackend().close.Run(choice);
}

void SetSystemPickerBackendForTesting(
    std::optional<SystemPickerBackend> backend) {
  TheOpenPicker().reset();
  CurrentBackend() = backend ? *std::move(backend) : RealBackend();
}

}  // namespace shaar::desktop_capture
