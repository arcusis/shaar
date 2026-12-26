// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@testable import ShaarVerification

@Suite struct EngineProbeMeasurementArgumentsTests {
  @Test func acceptsOnlySupportedCountsAndDistinguishesAbsentFromMalformedFlags() {
    let flag = EngineProbeMeasurementArguments.flag
    for count in [1, 10, 30, 50, 100, 1_000, 10_000] {
      let arguments = [flag, String(count)]
      #expect(EngineProbeMeasurementArguments.tabCount(in: arguments) == count)
      #expect(EngineProbeMeasurementArguments.hasValidTabCount(in: arguments))
    }

    #expect(EngineProbeMeasurementArguments.tabCount(in: []) == nil)
    #expect(EngineProbeMeasurementArguments.hasValidTabCount(in: []))
    #expect(EngineProbeMeasurementArguments.tabCount(in: [flag]) == nil)
    #expect(EngineProbeMeasurementArguments.tabCount(in: [flag, "many"]) == nil)
    #expect(EngineProbeMeasurementArguments.tabCount(in: [flag, "0"]) == 0)
    #expect(!EngineProbeMeasurementArguments.hasValidTabCount(in: [flag, "0"]))
    #expect(EngineProbeMeasurementArguments.tabCount(in: [flag, "101"]) == 101)
    #expect(!EngineProbeMeasurementArguments.hasValidTabCount(in: [flag, "101"]))
    #expect(
      EngineProbeMeasurementArguments.hasValidTabCount(in: [
        flag, "10000", "--probe-measure-spaces", "100",
      ]))
    #expect(
      !EngineProbeMeasurementArguments.hasValidTabCount(in: [
        flag, "10000", "--probe-measure-spaces", "3",
      ]))
    #expect(
      !EngineProbeMeasurementArguments.hasValidTabCount(in: [
        flag, "10000", "--probe-measure-spaces",
      ]))
    #expect(
      !EngineProbeMeasurementArguments.hasValidTabCount(in: ["--probe-measure-spaces", "100"]))
    #expect(
      !EngineProbeMeasurementArguments.hasValidTabCount(in: [flag, "bad", flag, "10"]))
    #expect(EngineProbeMeasurementArguments.tabCount(in: [flag, "10", flag, "30"]) == nil)
    #expect(!EngineProbeMeasurementArguments.hasValidTabCount(in: [flag, "10", flag, "30"]))
  }

  @Test func multiSpaceMeasurementUsesDistinctPagesAcrossTheEntireSession() throws {
    let fixture = URL(string: "http://127.0.0.1:4321/page-1")!
    let session = try EngineProbeMeasurementArguments.session(
      profile: BrowserProfile(name: "Measurement"), fixture: fixture, tabs: 10_000, spaces: 100)
    #expect(session.spaces.count == 100)
    #expect(session.spaces.allSatisfy { $0.tabs.count == 100 })
    #expect(Set(session.spaces.flatMap(\.tabs).map(\.url)).count == 10_000)
    #expect(session.selectedPage?.tab.url == fixture.appending(path: "page-1"))
    #expect(session.spaces.last?.tabs.last?.url == fixture.appending(path: "page-10000"))
    let flag = EngineProbeMeasurementArguments.spaceFlag
    for arguments in [
      ["--probe-measure-tabs", "10", flag, "100"],
      ["--probe-measure-tabs", "1000", flag, "10", flag, "10"],
      ["--probe-measure-tabs", "1000", flag, "zero"],
    ] {
      #expect(!EngineProbeMeasurementArguments.hasValidTabCount(in: arguments))
    }
  }

  @Test func largeMeasurementsOnlyMaterializeTheSelectedTab() {
    for count in [1_000, 10_000] {
      #expect(
        EngineProbeMeasurementArguments.modeDependencyFailure(
          arguments: [], tabCount: count) == nil)
      for modes in [
        ["--probe-measure-eager"], ["--probe-measure-eager", "--probe-measure-sleeping"],
      ] {
        #expect(
          EngineProbeMeasurementArguments.modeDependencyFailure(
            arguments: modes, tabCount: count) != nil)
        #expect(
          EngineProbeMeasurementArguments.modeDependencyFailure(
            arguments: modes, tabCount: 100) == nil)
      }
    }
  }

  @Test func measurementModesRequireTheirTabCountAndEagerSleepingBase() {
    #expect(
      EngineProbeMeasurementArguments.modeDependencyFailure(arguments: [], tabCount: nil) == nil)
    #expect(
      EngineProbeMeasurementArguments.modeDependencyFailure(
        arguments: ["--probe-measure-eager"], tabCount: nil)
        == "Eager measurement requires --probe-measure-tabs.")
    #expect(
      EngineProbeMeasurementArguments.modeDependencyFailure(
        arguments: ["--probe-measure-inspector"], tabCount: nil)
        == "Inspector measurement requires --probe-measure-tabs.")
    #expect(
      EngineProbeMeasurementArguments.modeDependencyFailure(
        arguments: ["--probe-measure-sleeping"], tabCount: nil)
        == "Sleeping measurement requires eagerly loaded measurement tabs.")
    #expect(
      EngineProbeMeasurementArguments.modeDependencyFailure(
        arguments: ["--probe-measure-sleeping"], tabCount: 10)
        == "Sleeping measurement requires eagerly loaded measurement tabs.")
    #expect(
      EngineProbeMeasurementArguments.modeDependencyFailure(
        arguments: ["--probe-measure-sleeping", "--probe-measure-eager"], tabCount: 10) == nil)
  }

  @Test func measurementModeIgnoresItsOwnFlagButRejectsOtherProbeModes() {
    let modes = ["--probe-measure-tabs", "--probe-localization", "--probe-basic-browsing"]
    #expect(
      !EngineProbeMeasurementArguments.conflictsWithOtherMode(
        arguments: ["--probe-measure-tabs", "10"], conflictingFlags: modes))
    #expect(
      EngineProbeMeasurementArguments.conflictsWithOtherMode(
        arguments: ["--probe-measure-tabs", "10", "--probe-localization"],
        conflictingFlags: modes))
  }
}
