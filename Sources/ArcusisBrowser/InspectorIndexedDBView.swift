// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

struct InspectorIndexedDBView: View {
  let model: InspectorStorageCockpitModel
  let snapshot: InspectorStorageCockpitModel.Snapshot

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      switch model.page {
      case .databases:
        StorageNames(title: InspectorToolsL10n.string("Databases"), snapshot: snapshot) { name in
          Task { await model.load(.stores(name)) }
        }
      case .stores(let db):
        StorageLiteral(value: db).textSelection(.enabled)
        Button(InspectorStorageCockpitModel.Action.deleteDatabase.title, role: .destructive) {
          model.request(.deleteDatabase)
        }
        Divider()
        StorageNames(title: InspectorToolsL10n.string("Object stores"), snapshot: snapshot) {
          name in
          Task { await model.load(.records(db, name, 0)) }
        }
      case .records(let db, let store, _):
        StorageLiteral(value: db).foregroundStyle(.secondary).textSelection(.enabled)
        StorageLiteral(value: store).accessibilityAddTraits(.isHeader).textSelection(.enabled)
        Button(InspectorStorageCockpitModel.Action.clearStore.title, role: .destructive) {
          model.request(.clearStore)
        }
        if snapshot.rows.isEmpty { Text(InspectorToolsL10n.string("No entries")) }
        ForEach(snapshot.rows.indices, id: \.self) { index in
          let row = snapshot.rows[index]
          Divider()
          StorageLiteral(value: row.key).bold().textSelection(.enabled)
            .accessibilityLabel(InspectorToolsL10n.string("Key")).accessibilityValue(row.key)
          StorageLiteral(value: row.preview).foregroundStyle(.secondary).textSelection(.enabled)
            .accessibilityLabel(InspectorToolsL10n.string("Value")).accessibilityValue(row.preview)
        }
      default: EmptyView()
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct StorageNames: View {
  let title: String
  let snapshot: InspectorStorageCockpitModel.Snapshot
  let select: (String) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).bold().accessibilityAddTraits(.isHeader)
      if snapshot.cachesUnavailable == true {
        Text(InspectorToolsL10n.string("Unavailable"))
      } else if snapshot.names.isEmpty && snapshot.limited != true {
        Text(InspectorToolsL10n.string("No entries")).foregroundStyle(.secondary)
      }
      ForEach(snapshot.names.indices, id: \.self) { index in
        let name = snapshot.names[index]
        Button {
          select(name)
        } label: {
          HStack {
            StorageLiteral(value: name).lineLimit(2).truncationMode(.middle)
            Image(systemName: "chevron.forward").accessibilityHidden(true)
          }.contentShape(Rectangle()).padding(.vertical, 4)
        }.buttonStyle(.plain)
        Divider()
      }
      if snapshot.limited == true {
        Text(InspectorToolsL10n.string("Some entries exceed the display limits."))
      }
    }
  }
}
