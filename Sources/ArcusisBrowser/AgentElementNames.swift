// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  /// The short names of the elements in a tab. A name stays with its element for as long as the
  /// document is there, and is never given to another one.
  struct AgentElementNames {
    private(set) var document = ""
    private(set) var loaderID: String?
    private var elements: [String: Int] = [:]
    private var names: [Int: String] = [:]
    private var last = 0

    subscript(name: String) -> Int? { elements[name] }

    /// The numbers of the engine begin anew in another document, so the old names end.
    mutating func start(_ document: String, loaderID: String? = nil) {
      if self.document == document, self.loaderID == loaderID, !document.isEmpty || loaderID != nil
      {
        return
      }
      self.loaderID = loaderID
      self.document = document
      elements = [:]
      names = [:]
    }

    mutating func name(for element: Int) -> String {
      if let name = names[element] { return name }
      last += 1
      let name = "e\(last)"
      names[element] = name
      elements[name] = element
      return name
    }
  }
#endif
