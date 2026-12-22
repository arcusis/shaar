// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation

  /// The engine reports an uncaught error of a page only as "Uncaught". This small script in the page
  /// keeps what the errors say until Shaar asks for it.
  enum AgentPageErrorScript {
    static let install = #"""
      (()=>{
        const key='__shaarPageErrorsV1';
        if(window!==top||globalThis[key])return;
        const rows=[];
        const keep=(kind,event)=>{rows.push({kind,event});if(rows.length>100)rows.shift();};
        const onError=event=>{if(event instanceof ErrorEvent)keep('error',event);};
        const onRejection=event=>keep('rejection',event);
        const describe=({kind,event})=>{
          if(kind==='error')return event.error?.stack?'Uncaught '+event.error.stack:event.message;
          return 'Uncaught (in promise) '+(event.reason?.stack||String(event.reason));
        };
        addEventListener('error',onError);
        addEventListener('unhandledrejection',onRejection);
        Object.defineProperty(globalThis,key,{configurable:true,value:{
          take(kind){
            for(;;){
              const index=rows.findIndex(row=>row.kind===kind);
              if(index<0)return null;
              const [row]=rows.splice(index,1);
              // The page took care of this one, so the engine did not report it.
              if(row.event.defaultPrevented)continue;
              try{return describe(row).slice(0,4096);}catch{return null;}
            }
          },
          dispose(){
            removeEventListener('error',onError);
            removeEventListener('unhandledrejection',onRejection);
            delete globalThis[key];
          }
        }});
      })()
      """#

    static let dispose = "globalThis.__shaarPageErrorsV1?.dispose()"

    /// The text of the oldest error that was not taken yet, of the kind the engine reported.
    static func take(_ reported: String?) -> String {
      let kind = reported?.contains("in promise") == true ? "rejection" : "error"
      return "globalThis.__shaarPageErrorsV1?.take('\(kind)')??null"
    }
  }
#endif
