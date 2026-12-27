// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation

  extension AgentControl {
    /// Called when the first window is there.
    func start(in browser: NativeBrowserHost) {
      let runtime = browser.events.runtime
      guard runtime.automationSupported else { return }
      let engine = ChromiumAgentEngine(runtime: runtime)
      let tabs = AgentTabs(browser: browser, engine: engine)
      let texts = AgentLongTexts()
      let tools = AgentPageTools(
        engine: engine, runtime: runtime, panelLeases: browser.events.panelLeases, texts: texts)
      tabs.inUse.onTakenBack = { [weak tools] in tools?.stop(in: $0) }
      let page = AgentPages(engine: engine, texts: texts) { [weak tabs] in
        tabs?.pointer(for: $0, in: $1)
      }
      tabs.inUse.onForgotten = { [weak page] tab in
        AgentPointers.shared.forget(tab)
        page?.snapshots[tab.uuidString] = nil
      }
      start(AgentService(tabs: tabs, page: page, tools: tools, texts: texts))
    }
  }
#endif
