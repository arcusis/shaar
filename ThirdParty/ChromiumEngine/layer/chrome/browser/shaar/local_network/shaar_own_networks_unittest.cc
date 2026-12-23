// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "services/network/own_networks.h"

#include <optional>
#include <string>
#include <utility>

#include "base/functional/bind.h"
#include "base/test/bind.h"
#include "base/test/task_environment.h"
#include "base/time/time.h"
#include "net/base/ip_address.h"
#include "net/base/ip_endpoint.h"
#include "net/base/network_change_notifier.h"
#include "net/base/network_interfaces.h"
#include "net/base/transport_info.h"
#include "services/network/local_network_access_checker.h"
#include "services/network/public/cpp/local_network_access_check_result.h"
#include "services/network/public/mojom/client_security_state.mojom.h"
#include "services/network/public/mojom/ip_address_space.mojom.h"
#include "services/network/public/mojom/url_loader_factory.mojom.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "url/gurl.h"
#include "url/origin.h"

namespace shaar::local_network {
namespace {

using Result = network::LocalNetworkAccessCheckResult;

// The addresses reserved for examples count as local, so these are public ones.
constexpr char kOwn[] = "3ffe:db8:1:2::10";
constexpr char kNeighbour[] = "3ffe:db8:1:2::99";
constexpr char kElsewhere[] = "3ffe:db8:ffff::1";

net::IPAddress Address(const std::string& literal) {
  net::IPAddress address;
  EXPECT_TRUE(address.AssignFromIPLiteral(literal));
  return address;
}

net::NetworkInterface Interface(const std::string& literal, uint32_t prefix) {
  net::NetworkInterface interface;
  interface.address = Address(literal);
  interface.prefix_length = prefix;
  return interface;
}

class OwnNetworksTest : public testing::Test {
 protected:
  void Start() {
    networks_.emplace(base::BindLambdaForTesting([this] { return found_; }));
  }

  void Settle() { environment_.RunUntilIdle(); }

  // What the network service decides about a request that reached `literal`.
  static Result Check(const std::string& literal, bool refused = true) {
    auto state = network::mojom::ClientSecurityState::New();
    state->is_web_secure_context = true;
    state->ip_address_space = network::mojom::IPAddressSpace::kPublic;
    if (refused)
      state->local_network_refusal = network::mojom::LocalNetworkRefusal::New();
    const GURL url("https://site.test/");
    network::LocalNetworkAccessChecker checker(
        url, url::Origin::Create(url), network::mojom::IPAddressSpace::kUnknown,
        state.get(), network::mojom::kURLLoadOptionNone);
    return checker.Check(net::IPEndPoint(Address(literal), 443));
  }

  // The same for a fetch that a certificate asks for. It belongs to no tab.
  static bool IsCertificateFetchBlocked(
      const std::string& literal,
      net::TransportType type = net::TransportType::kDirect) {
    const GURL first("http://certificates.test/issuer");
    network::LocalNetworkAccessChecker checker(
        first, std::nullopt, network::mojom::IPAddressSpace::kUnknown, nullptr,
        network::mojom::kURLLoadOptionBlockThisDevice);
    EXPECT_NE(Result::kBlockedByLoadOption,
              checker.Check(net::IPEndPoint(Address(kElsewhere), 80)));
    checker.ResetForRedirect(GURL("http://second.test/issuer"));
    net::TransportInfo info;
    info.type = type;
    info.endpoint = net::IPEndPoint(Address(literal), 80);
    return checker.Check(info) == Result::kBlockedByLoadOption;
  }

  static bool IsRefused(const std::string& literal) {
    return Check(literal) == Result::kBlockedByPolicyBlock;
  }

  base::test::TaskEnvironment environment_{
      base::test::TaskEnvironment::TimeSource::MOCK_TIME};
  std::optional<net::NetworkInterfaceList> found_ =
      net::NetworkInterfaceList{Interface(kOwn, 64)};
  std::optional<network::OwnNetworks> networks_;
};

TEST_F(OwnNetworksTest, PublicAddressOfThisDeviceAndItsNetworkIsRefused) {
  Start();
  Settle();
  EXPECT_TRUE(IsRefused(kOwn));
  EXPECT_TRUE(IsRefused(kNeighbour));
  EXPECT_FALSE(IsRefused(kElsewhere));
}

TEST_F(OwnNetworksTest, OrdinaryTabReachesItAsBefore) {
  Start();
  Settle();
  EXPECT_NE(Result::kBlockedByPolicyBlock, Check(kOwn, /*refused=*/false));
  networks_.reset();
  EXPECT_NE(Result::kBlockedByPolicyBlock, Check(kOwn, /*refused=*/false));
}

TEST_F(OwnNetworksTest, NothingIsLetThroughWhileTheAddressesAreNotKnown) {
  EXPECT_TRUE(IsRefused(kElsewhere));
  Start();
  EXPECT_TRUE(IsRefused(kElsewhere));
  Settle();
  EXPECT_FALSE(IsRefused(kElsewhere));

  networks_->OnIPAddressChanged(
      net::NetworkChangeNotifier::IP_ADDRESS_CHANGE_NORMAL);
  EXPECT_TRUE(IsRefused(kElsewhere));
  Settle();
  EXPECT_FALSE(IsRefused(kElsewhere));
}

TEST_F(OwnNetworksTest, AFailedReadingRefusesAndIsRepeated) {
  found_.reset();
  Start();
  Settle();
  found_ = net::NetworkInterfaceList{Interface(kOwn, 64)};
  EXPECT_TRUE(IsRefused(kElsewhere));
  Settle();
  EXPECT_FALSE(IsRefused(kElsewhere));
  EXPECT_TRUE(IsRefused(kOwn));
}

TEST_F(OwnNetworksTest, AChangeThatNobodyReportsIsFoundWhileInUse) {
  Start();
  Settle();
  found_->push_back(Interface("3ffe:db8:7::1", 64));
  environment_.FastForwardBy(base::Seconds(2));
  EXPECT_FALSE(IsRefused(kElsewhere));
  Settle();
  EXPECT_TRUE(IsRefused("3ffe:db8:7::1"));
}

TEST_F(OwnNetworksTest, CertificateFetchesDoNotLeadToThisDevice) {
  found_->push_back(Interface("192.168.7.20", 24));
  Start();
  Settle();
  for (const char* own : {"127.0.0.1", "127.8.8.8", "::1", "0.0.0.0", "::",
                          "192.168.7.20", "::ffff:192.168.7.20", kOwn}) {
    EXPECT_TRUE(IsCertificateFetchBlocked(own)) << own;
  }
}

TEST_F(OwnNetworksTest, CertificateServersInTheNetworkStayReachable) {
  found_->push_back(Interface("192.168.7.20", 24));
  Start();
  Settle();
  for (const char* other :
       {"192.168.7.21", "10.1.2.3", "fd00::5", kNeighbour, kElsewhere}) {
    EXPECT_FALSE(IsCertificateFetchBlocked(other)) << other;
  }
  // A proxy on this device reaches the server for the fetch.
  EXPECT_FALSE(
      IsCertificateFetchBlocked("127.0.0.1", net::TransportType::kProxied));
}

TEST_F(OwnNetworksTest, CertificateFetchesDoNotWaitForTheAddresses) {
  EXPECT_FALSE(IsCertificateFetchBlocked("192.168.7.21"));
  Start();
  EXPECT_FALSE(IsCertificateFetchBlocked("192.168.7.21"));
  EXPECT_FALSE(IsCertificateFetchBlocked(kOwn));
  EXPECT_TRUE(IsCertificateFetchBlocked("127.0.0.1"));
  Settle();
  EXPECT_TRUE(IsCertificateFetchBlocked(kOwn));
}

TEST_F(OwnNetworksTest, AVeryWideNetworkDoesNotBlockTheInternet) {
  found_ = net::NetworkInterfaceList{Interface(kOwn, 1),
                                     Interface("20.30.40.50", 1)};
  Start();
  Settle();
  EXPECT_TRUE(IsRefused(kOwn));
  EXPECT_TRUE(IsRefused("20.30.40.50"));
  EXPECT_FALSE(IsRefused(kElsewhere));
  EXPECT_FALSE(IsRefused("20.99.1.1"));
}

}  // namespace
}  // namespace shaar::local_network
