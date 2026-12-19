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
    # Keep the mobile attachment hit target separate from the composer and help text.
    ("       <div className=\"compose-row\"><div className=\"file-actions\"><FileTools key={fileSession} files={files} onFiles={setFiles} onLoading={setReadingFiles} onError={setFileError} disabled={busy}/><span>{nativeDesign?(selected?.label??'Select a provider'):(selected?selected.model:'Select a provider to begin')+' · Shift+Enter for a new line'}</span></div>", '       <div className="compose-row" style={{justifyContent:"flex-end"}}>'),
    # Mobile suggestions stay with the composer, outside the clipping conversation scroller.
    ("       <div className=\"suggestions\">{['Plan a project','Review some code','Explain a concept'].map(x=><button key={x} onClick={()=>setDraft(x)}>{x}{nativeDesign&&<svg className=\"suggestion-arrow\" aria-hidden=\"true\" viewBox=\"0 0 12 12\" fill=\"none\" stroke=\"currentColor\" strokeWidth=\"1.15\"><path d=\"M3 9 9 3M4 3h5v5\"/></svg>}</button>)}</div>\n", ""),
    ("    <div className=\"chat-bottom\">\n", "    <div className=\"chat-bottom\">\n     <div className=\"file-actions\" style={{display:'grid',gridTemplateColumns:'1fr auto 1fr',alignItems:'start',gap:8,minHeight:44}}>\n      <span aria-hidden=\"true\"/>\n      <div style={{display:\"grid\",justifyItems:\"center\"}}><FileTools key={fileSession} files={files} onFiles={setFiles} onLoading={setReadingFiles} onError={setFileError} disabled={busy}/></div>\n      <span style={{minWidth:0,pointerEvents:'none',alignSelf:'center'}}>{selected?.label??'Select a provider'}</span>\n     </div>\n     {history.length===0&&<div className=\"suggestions\" role=\"group\" aria-label=\"Prompt suggestions\">\n      {['Plan a project','Review some code','Explain a concept'].map(prompt=>\n       <button key={prompt} type=\"button\" onClick={()=>setDraft(prompt)} onPointerUp={event=>{\n        if(event.pointerType!==\"touch\"||!event.isPrimary)return;\n        const box=event.currentTarget.getBoundingClientRect();\n        if(event.clientX>=box.left&&event.clientX<=box.right&&event.clientY>=box.top&&event.clientY<=box.bottom)setDraft(prompt);\n       }} style={{minHeight:44,touchAction:'manipulation'}}>{prompt}</button>)}\n     </div>}\n"),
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

# Use the composer touch path and render the attachment actions inline on iOS.
edit("FileTools.tsx", [
    (" const button=useRef<HTMLButtonElement>(null),panel=useRef<HTMLDivElement>(null);", " const button=useRef<HTMLButtonElement>(null),panel=useRef<HTMLDivElement>(null),lastTouch=useRef(-Infinity);"),
    (" useEffect(()=>{\n  if(!open||!panel.current||!button.current)return;\n  const place=()=>{const rect=button.current!.getBoundingClientRect();const p=panel.current!;\n   p.style.left=Math.max(8,Math.min(rect.left,innerWidth-p.offsetWidth-8))+'px';\n   p.style.top=Math.max(8,rect.top-p.offsetHeight-6)+'px';};\n  place();panel.current.querySelector('button')?.focus();\n  function outside(e:PointerEvent){if(!panel.current?.contains(e.target as Node)&&!button.current?.contains(e.target as Node))setOpen(false);}\n  function escape(e:KeyboardEvent){if(e.key==='Escape'){setOpen(false);button.current?.focus();}}\n  document.addEventListener('pointerdown',outside);document.addEventListener('keydown',escape);window.addEventListener('resize',place);\n  return ()=>{document.removeEventListener('pointerdown',outside);document.removeEventListener('keydown',escape);window.removeEventListener('resize',place);};\n },[open]);", " useEffect(()=>{\n  if(!open)return;\n  function outside(event:PointerEvent){\n   if(event.target instanceof Node&&!button.current?.contains(event.target)&&!panel.current?.contains(event.target))setOpen(false);\n  }\n  function escape(event:KeyboardEvent){if(event.key==='Escape'){setOpen(false);button.current?.focus();}}\n  document.addEventListener('pointerdown',outside);document.addEventListener('keydown',escape);\n  return ()=>{document.removeEventListener('pointerdown',outside);document.removeEventListener('keydown',escape);};\n },[open]);"),
    (" return <><button ref={button} type=\"button\" className=\"add-file\" aria-label=\"Add photos or files\" aria-expanded={open} title=\"Add photos or files\"\n  disabled={disabled||reading.current} onClick={()=>setOpen(!open)}>+</button>\n  {open&&createPortal(<div ref={panel} className=\"file-menu\" role=\"group\" aria-label=\"Add attachments\">\n   {(Object.keys(icons) as (keyof typeof icons)[]).map(label=><button key={label} type=\"button\" onClick={()=>{\n    setOpen(false);button.current?.focus();\n    if(label==='Camera'){if(matchMedia('(pointer:coarse)').matches)camera.current?.click();else {\n      const native=(window as Window & {omhCamera?:{request:()=>Promise<boolean>}}).omhCamera;\n      if(!native)setCapture(true);\n      else void native.request().then(ok=>{if(ok&&active.current)setCapture(true);}).catch(()=>onError('Camera unavailable.'));\n     }}\n    else (label==='Photos'?photo:picker).current?.click();\n   }}><svg aria-hidden=\"true\" viewBox=\"0 0 24 24\"><path d={icons[label]}/></svg>{label}</button>)}\n  </div>,document.body)}", " return <><button ref={button} type=\"button\" className=\"add-file\" aria-label=\"Add photos or files\" aria-expanded={open}\n  aria-controls={open?'omh-ios-file-menu':undefined} title=\"Add photos or files\" disabled={disabled||reading.current}\n  style={{minWidth:44,minHeight:44,touchAction:'manipulation'}}\n  onPointerUp={event=>{\n   if(event.pointerType!=='touch'||!event.isPrimary||disabled||reading.current)return;\n   const box=event.currentTarget.getBoundingClientRect();\n   if(event.clientX<box.left||event.clientX>box.right||event.clientY<box.top||event.clientY>box.bottom)return;\n   lastTouch.current=performance.now();setOpen(current=>!current);\n  }}\n  onClick={event=>{\n   if(disabled||reading.current)return;\n   const touchClick=event.detail!==0&&performance.now()-lastTouch.current<800;\n   lastTouch.current=-Infinity;\n   if(!touchClick)setOpen(current=>!current);\n  }}>+</button>\n  {open&&<div ref={panel} id=\"omh-ios-file-menu\" className=\"file-menu\" role=\"group\" aria-label=\"Add attachments\" style={{position:'static',display:'flex',flexWrap:'wrap',gap:4}}>\n   {(Object.keys(icons) as (keyof typeof icons)[]).map(label=><button key={label} type=\"button\" onClick={()=>{\n    setOpen(false);button.current?.focus();\n    if(label==='Camera'){if(matchMedia('(pointer:coarse)').matches)camera.current?.click();else {\n      const native=(window as Window & {omhCamera?:{request:()=>Promise<boolean>}}).omhCamera;\n      if(!native)setCapture(true);\n      else void native.request().then(ok=>{if(ok&&active.current)setCapture(true);}).catch(()=>onError('Camera unavailable.'));\n     }}\n    else (label==='Photos'?photo:picker).current?.click();\n   }}><svg aria-hidden=\"true\" viewBox=\"0 0 24 24\"><path d={icons[label]}/></svg>{label}</button>)}\n  </div>}"),
    ("import {createPortal} from 'react-dom';\n", ""),
])
