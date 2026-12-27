// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

struct InspectorServiceWorkerView: View {
  let model: InspectorStorageCockpitModel
  let snapshot: InspectorStorageCockpitModel.Snapshot

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if case .entries(let name, _) = model.page {
        StorageLiteral(value: name).textSelection(.enabled).accessibilityAddTraits(.isHeader)
        Button(InspectorStorageCockpitModel.Action.deleteCache.title, role: .destructive) {
          model.request(.deleteCache)
        }
        if snapshot.rows.isEmpty { Text(InspectorToolsL10n.string("No entries")) }
        ForEach(snapshot.rows.indices, id: \.self) { index in
          let row = snapshot.rows[index]
          Divider()
          StorageLiteral(value: row.key).textSelection(.enabled)
          StorageLiteral(value: row.preview).foregroundStyle(.secondary).textSelection(.enabled)
          if row.deletable == true {
            Button(InspectorToolsL10n.string("Delete"), role: .destructive) {
              model.request(.deleteEntry(row.key))
            }.accessibilityValue(row.key)
          } else {
            Text(InspectorToolsL10n.string("Duplicate or oversized URL · read only"))
          }
        }
      } else {
        Text(InspectorToolsL10n.string("Service workers")).bold().accessibilityAddTraits(.isHeader)
        Button(InspectorToolsL10n.string("Bypass for Network")) { Task { await model.bypass() } }
        Text(InspectorToolsL10n.string("Reload once without the service worker or HTTP cache."))
          .foregroundStyle(.secondary)
        if snapshot.workersUnavailable == true {
          Text(InspectorToolsL10n.string("Unavailable"))
        } else if snapshot.workers.isEmpty && snapshot.workersLimited != true {
          Text(InspectorToolsL10n.string("No entries")).foregroundStyle(.secondary)
        }
        ForEach(snapshot.workers.indices, id: \.self) { index in
          worker(snapshot.workers[index])
        }
        if snapshot.workersLimited == true {
          Text(InspectorToolsL10n.string("Some entries exceed the display limits."))
        }
        Divider()
        StorageNames(title: InspectorToolsL10n.string("CacheStorage"), snapshot: snapshot) { name in
          Task { await model.load(.entries(name, 0)) }
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private func worker(_ worker: InspectorStorageCockpitModel.Worker) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Divider()
      field(InspectorToolsL10n.string("Scope"), worker.scope)
      if let url = worker.installing { field(InspectorToolsL10n.string("Installing"), url) }
      if let url = worker.waiting { field(InspectorToolsL10n.string("Waiting"), url) }
      if let url = worker.active { field(InspectorToolsL10n.string("Active"), url) }
      ViewThatFits(in: .horizontal) {
        HStack { controls(worker) }.fixedSize()
        VStack(alignment: .leading) { controls(worker) }
      }
    }
  }

  @ViewBuilder private func controls(_ worker: InspectorStorageCockpitModel.Worker) -> some View {
    control(.update(worker.scope), scope: worker.scope)
    control(.skipWaiting(worker.scope), scope: worker.scope).disabled(worker.waiting == nil)
    control(.unregister(worker.scope), scope: worker.scope, role: .destructive)
  }

  private func control(
    _ action: InspectorStorageCockpitModel.Action, scope: String, role: ButtonRole? = nil
  ) -> some View {
    Button(action.title, role: role) { Task { await model.performWorkerAction(action) } }
      .accessibilityValue(scope)
  }

  private func field(_ title: String, _ url: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title).foregroundStyle(.secondary)
      StorageLiteral(value: url).textSelection(.enabled)
    }.accessibilityElement(children: .combine)
  }
}
