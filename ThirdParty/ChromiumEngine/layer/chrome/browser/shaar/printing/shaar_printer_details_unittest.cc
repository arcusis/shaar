// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include <cups/cups.h>

#include <memory>
#include <string>
#include <vector>

#include "base/memory/raw_ref.h"
#include "base/memory/scoped_refptr.h"
#include "printing/backend/cups_connection.h"
#include "printing/backend/mock_cups_printer.h"
#include "printing/backend/print_backend.h"
#include "printing/backend/print_backend_cups_ipp.h"
#include "testing/gmock/include/gmock/gmock.h"
#include "testing/gtest/include/gtest/gtest.h"

namespace printing {
namespace {

using testing::ElementsAre;
using testing::IsEmpty;
using testing::NiceMock;
using testing::Return;

std::unique_ptr<CupsPrinter> Printer(const std::string& name) {
  auto printer = std::make_unique<NiceMock<MockCupsPrinter>>();
  ON_CALL(*printer, GetName()).WillByDefault(Return(name));
  ON_CALL(*printer, GetInfo()).WillByDefault(Return(name + " info"));
  ON_CALL(*printer, GetMakeAndModel()).WillByDefault(Return(name + " model"));
  return printer;
}

// Two printers are set up. Counts the lookups that would leave this Mac.
class FakeConnection : public CupsConnection {
 public:
  explicit FakeConnection(int& network_lookups)
      : network_lookups_(network_lookups) {}

  bool GetDests(std::vector<std::unique_ptr<CupsPrinter>>& printers) override {
    printers.clear();
    printers.push_back(Printer("hall"));
    printers.push_back(Printer("study"));
    return true;
  }
  std::unique_ptr<CupsPrinter> GetPrinter(const std::string& name) override {
    ++*network_lookups_;
    return nullptr;
  }
  bool GetJobs(const std::vector<std::string>& printer_ids,
               std::vector<QueueStatus>* jobs) override {
    return false;
  }
  bool GetPrinterStatus(const std::string& printer_id,
                        PrinterStatus* printer_status) override {
    return false;
  }
  int last_error() const override { return 0; }
  std::string last_error_message() const override { return std::string(); }

 private:
  const raw_ref<int> network_lookups_;
};

// Patch 0203: the details that go with a print job come from the printers set
// up on this Mac, and never from a search of the local network.
class ShaarPrinterDetailsTest : public testing::Test {
 protected:
  std::vector<std::string> DetailsOf(const std::string& printer_name) {
    scoped_refptr<PrintBackend> backend =
        base::MakeRefCounted<PrintBackendCupsIpp>(
            std::make_unique<FakeConnection>(network_lookups_));
    return backend->GetPrinterDriverInfo(printer_name);
  }

  int network_lookups_ = 0;
};

TEST_F(ShaarPrinterDetailsTest, PrinterOnThisMacIsDescribed) {
  EXPECT_THAT(DetailsOf("study"),
              ElementsAre("study info", "study model", cupsUserAgent()));
  EXPECT_EQ(0, network_lookups_);
}

TEST_F(ShaarPrinterDetailsTest, OtherNamesAreNotSearchedOnTheNetwork) {
  // macOS names the printer " " while none is set up.
  EXPECT_THAT(DetailsOf(" "), IsEmpty());
  EXPECT_THAT(DetailsOf("attic"), IsEmpty());
  EXPECT_EQ(0, network_lookups_);
}

}  // namespace
}  // namespace printing
