// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import JavaScriptCore
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  @MainActor
  @Suite struct AgentWebMCPTests {
    private func run(
      _ setup: String, name: String? = nil, input: JSONValue = [:]
    ) throws -> JSONValue {
      let context = try #require(JSContext())
      var params: [String: JSONValue] = ["webmcp": "list"]
      if let name { params = ["webmcp": "call", "name": .string(name), "arguments": input] }
      let script = try AgentWebMCP.script(for: AgentRequest(.text, params))
      context.evaluateScript(
        """
        const document = {querySelectorAll: () => []}, navigator = {};
        let reply;
        \(setup)
        \(script).then(value => reply = value, error => reply = {error:error.message});
        """)
      #expect(context.exception == nil)
      let json = try #require(context.evaluateScript("JSON.stringify(reply)")?.toString())
      return try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    }

    @Test func readsNativeHandlesAndLegacyTools() throws {
      let setup = """
        const handle = Object.create({name:'find',description:'Find',inputSchema:{type:'object'}});
        document.modelContext = {
          async getTools() { return [handle]; },
          executeTool(t, args) { if (t !== handle) throw Error('wrong handle'); return args; }
        };
        navigator.modelContext = {
          listTools: () => ({tools:[{name:'find'}, {name:'older',inputSchema:'{"type":"object"}'}]}),
          callTool: (name,args) => [name,args.count]
        };
        """
      let tools = try run(setup)["tools"]
      #expect(tools?.arrayValue?.count == 2)
      #expect(tools?[0]?["description"] == "Find")
      #expect(tools?[1]?["inputSchema"] == ["type": "object"])
      let input: JSONValue = ["q": "a'\"\\n); throw Error(1)//", "__proto__": ["safe": true]]
      #expect(try run(setup, name: "find", input: input)["result"] == input)
      #expect(try run(setup, name: "older", input: ["count": 3])["result"] == ["older", 3])
      #expect(try run("") == ["tools": []])
      #expect(try run("", name: "missing")["error"] == "Unknown WebMCP tool: missing")
    }

    @Test func olderContextsCanExecuteByNameOrWithSerializedInput() throws {
      let setup = """
        navigator.modelContext = {
          listTools: () => [{name:'named'}],
          executeTool: (name, args) => [name, args.value]
        };
        document.modelContext = {
          getTools: () => [{name:'handle',inputSchema:'{}'}],
          executeTool: (tool, json) => [tool.name, JSON.parse(json).value]
        };
        """
      #expect(try run(setup, name: "named", input: ["value": 1]) == ["result": ["named", 1]])
      #expect(try run(setup, name: "handle", input: ["value": 2]) == ["result": ["handle", 2]])
    }

    @Test func doesNotRetryOrScrapeAfterExecution() throws {
      let setup = """
        document.querySelectorAll = () => { throw Error('form lookup'); };
        navigator.modelContext = {listTools: () => [
          {name:'ok',execute: async args => args.a},
          {name:'fail',execute: () => {throw Error('failed once');}}
        ]};
        """
      #expect(try run(setup, name: "ok", input: ["a": 42]) == ["result": 42])
      #expect(try run(setup, name: "fail") == ["error": "failed once"])
    }

    @Test func usesOnlyDeclaredFormsAndRespectsManualSubmission() throws {
      let setup = """
        class Event { constructor(type) { this.type = type; } }
        const events = [];
        const field = {tagName:'INPUT',name:'q',type:'text',required:true,
          getAttribute:()=>null,dispatchEvent:e=>events.push(e.type)};
        const form = {
          getAttribute:key=>key==='toolname'?'find':'Search',hasAttribute:()=>false,
          elements:[field,{tagName:'INPUT',name:'secret',type:'hidden',value:'private'}],
          checkValidity:()=>field.value==='books',
          requestSubmit() { if (events.join(',')!=='input,change') throw Error('missing events'); }
        };
        document.querySelectorAll = selector => selector === 'form[toolname]' ? [form] : [];
        """
      let tool = try run(setup)["tools"]?[0]
      #expect(tool?["name"] == "find")
      #expect(tool?["inputSchema"]?["required"] == ["q"])
      #expect(tool?["inputSchema"]?["properties"]?["secret"] == nil)
      #expect(try run(setup, name: "find")["error"] == "Missing field: q")
      #expect(
        try run(setup, name: "find", input: ["secret": "x"])["error"] == "Invalid field: secret")
      #expect(try run(setup, name: "find", input: ["q": "bad"])["error"] == "Invalid form input.")
      #expect(try run(setup, name: "find", input: ["q": "books"]) == ["requiresSubmit": true])
      let auto = setup + "\nform.hasAttribute = key => key === 'toolautosubmit';"
      #expect(try run(auto, name: "find", input: ["q": "books"]) == ["requestedSubmit": true])
    }

    @Test func routesThroughTheTabWithoutTakingASnapshot() async throws {
      let engine = FakeAgentEngine()
      let texts = AgentLongTexts()
      let pages = AgentPages(engine: engine, texts: texts)
      let service = AgentService(tabs: FakeAgentTabs(), page: pages, tools: pages, texts: texts)
      engine.scriptResult = ["tools": [["name": "find"]]]
      let list = await service.answer(AgentRequest(.text, ["tab": "t", "webmcp": "list"]))
      #expect(list.result?["turn"]?["tools"]?[0]?["name"] == "find")
      engine.scriptResult = ["result": 14]
      let call = await service.answer(
        AgentRequest(.text, ["tab": "t", "webmcp": "call", "name": "find"]))
      #expect(call.result?["turn"]?["result"] == 14)
      #expect(engine.calls.map(\.command) == [.script, .script])
      #expect(engine.calls.allSatisfy { $0.params["awaitPromise"] as? Bool == true })
    }
  }
#endif
