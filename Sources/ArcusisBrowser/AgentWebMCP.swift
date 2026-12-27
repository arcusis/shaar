// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  enum AgentWebMCP {
    /// Discover and execute in the same document. Tool handles cannot be serialized or
    /// reused across navigations. Never retry a failed invocation via another API.
    static func script(for request: AgentRequest) throws -> String {
      let input = try JSONEncoder().encode(request.params.filter { $0.key != "tab" })
      let json = AgentPageScript.quoted(String(decoding: input, as: UTF8.self))
      return """
        (async () => {
          const {webmcp, name, arguments: args = {}} = JSON.parse(\(json));
          const calling = webmcp === 'call';
          const tools = new Map();
          const contexts = new Set([document.modelContext, navigator.modelContext]);
          for (const context of contexts) {
            if (!context) continue;
            const list = context.getTools ?? context.listTools;
            if (typeof list !== 'function') continue;
            const found = await list.call(context);
            for (const tool of found?.tools ?? found ?? []) {
              if (!tool.name || tools.has(tool.name)) continue;
              if (calling && tool.name === name) {
                let result;
                if (typeof tool.execute === 'function') result = await tool.execute(args);
                else if (typeof context.executeTool === 'function') {
                  const input = context.getTools && typeof tool.inputSchema === 'string'
                    ? JSON.stringify(args) : args;
                  result = await context.executeTool(context.getTools ? tool : name, input);
                } else if (typeof context.callTool === 'function') {
                  result = await context.callTool(name, args);
                } else throw Error('The page cannot execute this tool.');
                return {result: result ?? null};
              }
              let inputSchema = tool.inputSchema ?? {type:'object'};
              if (typeof inputSchema === 'string') inputSchema = JSON.parse(inputSchema);
              tools.set(tool.name, {name:tool.name, description:tool.description ?? '', inputSchema});
            }
          }
          // Only explicitly declared forms participate. Never read current field values.
          for (const form of document.querySelectorAll('form[toolname]')) {
            const id = form.getAttribute('toolname');
            if (!id || tools.has(id) || (calling && id !== name)) continue;
            const fields = Array.from(form.elements).filter(f => f.name && !f.disabled &&
              ['INPUT','TEXTAREA','SELECT'].includes(f.tagName) &&
              !['button','submit','reset','image','file','hidden','password'].includes(f.type));
            const properties = Object.create(null), required = new Set();
            for (const f of fields) {
              const type = f.type === 'checkbox' ? 'boolean' :
                ['number','range'].includes(f.type) ? 'number' : 'string';
              properties[f.name] = {type, description:f.getAttribute('toolparamdescription') ?? ''};
              if (f.required) required.add(f.name);
            }
            if (!calling) {
              tools.set(id, {name:id, description:form.getAttribute('tooldescription') ?? '',
                inputSchema:{type:'object', properties, required:[...required]}});
              continue;
            }
            for (const key of Object.keys(args)) {
              if (typeof args[key] !== properties[key]?.type) throw Error('Invalid field: ' + key);
            }
            for (const key of required) {
              if (!Object.hasOwn(args, key)) throw Error('Missing field: ' + key);
            }
            for (const f of fields) {
              if (!Object.hasOwn(args, f.name)) continue;
              const value = args[f.name];
              if (f.type === 'checkbox') f.checked = value;
              else if (f.type === 'radio') f.checked = f.value === value;
              else f.value = String(value);
              for (const type of ['input','change']) f.dispatchEvent(new Event(type, {bubbles:true}));
            }
            if (!form.checkValidity()) throw Error('Invalid form input.');
            if (!form.hasAttribute('toolautosubmit')) return {requiresSubmit:true};
            form.requestSubmit();
            return {requestedSubmit:true};
          }
          if (calling) throw Error('Unknown WebMCP tool: ' + name);
          return {tools:[...tools.values()]};
        })()
        """
    }
  }
#endif
