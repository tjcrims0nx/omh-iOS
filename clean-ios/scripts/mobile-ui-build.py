"""Apply narrow iOS integration changes to the pinned OpenUI build inputs."""
from pathlib import Path
import sys

root = Path(sys.argv[1]) / "frontend-next" / "src"

def edit(file, changes):
    path = root / file
    source = path.read_text()
    for old, new in changes:
        if source.count(old) != 1:
            raise SystemExit(f"{file}: upstream changed the expected mobile adaptation: {old!r}")
        source = source.replace(old, new, 1)
    path.write_text(source)

# The iOS host authenticates with Basic at the same-origin companion over TLS,
# not with the desktop web console's second, Bearer-token login.
edit("App.tsx", [
    # Keep the add control in the form but above the text area, outside the bottom gesture edge.
    ("       <div className=\"compose-row\"><div className=\"file-actions\"><FileTools key={fileSession} files={files} onFiles={setFiles} onLoading={setReadingFiles} onError={setFileError} disabled={busy}/><span>{nativeDesign?(selected?.label??'Select a provider'):(selected?selected.model:'Select a provider to begin')+' · Shift+Enter for a new line'}</span></div>", '       <div className="compose-row" style={{justifyContent:"flex-end"}}>'),
    ("       <div className={nativeDesign?'liquid-compose-input':undefined}>", "       <div className=\"file-actions\"><FileTools key={fileSession} files={files} onFiles={setFiles} onLoading={setReadingFiles} onError={setFileError} disabled={busy}/><span>{nativeDesign?(selected?.label??'Select a provider'):(selected?selected.model:'Select a provider to begin')+' · Shift+Enter for a new line'}</span></div>\n       <div className={nativeDesign?'liquid-compose-input':undefined}>"),
    # Mobile suggestions stay with the composer, outside the clipping conversation scroller.
    ("       <div className=\"suggestions\">{['Plan a project','Review some code','Explain a concept'].map(x=><button key={x} onClick={()=>setDraft(x)}>{x}{nativeDesign&&<svg className=\"suggestion-arrow\" aria-hidden=\"true\" viewBox=\"0 0 12 12\" fill=\"none\" stroke=\"currentColor\" strokeWidth=\"1.15\"><path d=\"M3 9 9 3M4 3h5v5\"/></svg>}</button>)}</div>\n", ""),
    ("    <div className=\"chat-bottom\">\n", "    <div className=\"chat-bottom\">\n     {history.length===0&&<div className=\"suggestions\" role=\"group\" aria-label=\"Prompt suggestions\">\n      {['Plan a project','Review some code','Explain a concept'].map(prompt=>\n       <button key={prompt} type=\"button\" onClick={()=>setDraft(prompt)} onPointerUp={event=>{\n        if(event.pointerType!==\"touch\"||!event.isPrimary)return;\n        const box=event.currentTarget.getBoundingClientRect();\n        if(event.clientX>=box.left&&event.clientX<=box.right&&event.clientY>=box.top&&event.clientY<=box.bottom)setDraft(prompt);\n       }} style={{minHeight:44,touchAction:'manipulation'}}>{prompt}</button>)}\n     </div>}\n"),
    ('<textarea id="message"', '<textarea id="message" aria-label="Message composer"'),
    ("function sameOriginChat(){\n const host=window.location.hostname;\n return host==='127.0.0.1'||host==='localhost';\n}\n", ""),
    ("const local=sameOriginChat();", "const local=true; // Mobile HTTPS companion authenticates the web view."),
    ('''   <button onClick={()=>{setShowConnect(true);setTokenDraft('');}} className="settings-button">Connect</button>''', ""),
    ('<RuntimeView view={view} token={token} local={local}', '<RuntimeView key={view} view={view} token={token} local={local} readOnlyCompanion'),
])
edit("RuntimeView.tsx", [
    ("local:boolean; onConnect:", "local:boolean; readOnlyCompanion?:boolean; onConnect:"),
    ("function RuntimeView({view,token,local,onConnect}", "function RuntimeView({view,token,local,readOnlyCompanion=false,onConnect}"),
    ("if(!local)return actions;", "if(!local||readOnlyCompanion)return actions;"),
    ('className="runtime-refresh" disabled={loading}', 'className="runtime-refresh" aria-label={readOnlyCompanion?(loading?"Refreshing ":state&&!error?"Refresh ":"Retry ")+info.heading:undefined} disabled={loading}'),
    ("view==='Tasks'&&local&&", "view==='Tasks'&&local&&!readOnlyCompanion&&"),
    ("{local&&<div className=\"evidence-actions\">", "{local&&!readOnlyCompanion&&<div className=\"evidence-actions\">"),
    ("{local&&evidence.connected&&state.adminActionsAvailable&&", "{local&&!readOnlyCompanion&&evidence.connected&&state.adminActionsAvailable&&"),
    ("{!evidence.dbPath&&<p>Not registered.", "{!readOnlyCompanion&&!evidence.dbPath&&<p>Not registered."),
    ("{!local&&<p className=\"evidence-note\">Plugin controls", "{readOnlyCompanion&&<p className=\"evidence-note\">Use the native Bridge control to query read-only evidence.</p>}\n    {!local&&<p className=\"evidence-note\">Plugin controls"),
])

# Keep the attachment control usable when WebKit delivers a touch release before a synthesized click.
edit("FileTools.tsx", [
    (" const button=useRef<HTMLButtonElement>(null),panel=useRef<HTMLDivElement>(null);", " const button=useRef<HTMLButtonElement>(null),panel=useRef<HTMLDivElement>(null);\n const mobileMenuTouch=useRef<number|null>(null);"),
    ("  disabled={disabled||reading.current} onClick={()=>setOpen(!open)}>+</button>", "  disabled={disabled||reading.current} style={{minWidth:44,minHeight:44,touchAction:'manipulation'}}\n  onPointerUp={event=>{\n   if(event.pointerType!=='touch'||!event.isPrimary)return;\n   const r=event.currentTarget.getBoundingClientRect();\n   if(event.clientX<r.left||event.clientX>r.right||event.clientY<r.top||event.clientY>r.bottom)return;\n   mobileMenuTouch.current=performance.now();setOpen(value=>!value);\n  }}\n  onClick={()=>{\n   const touch=mobileMenuTouch.current;\n   mobileMenuTouch.current=null;\n   if(touch!==null&&performance.now()-touch<500)return;\n   setOpen(value=>!value);\n  }}>+</button>"),
])
