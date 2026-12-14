///|
let page : String =
  #|<!doctype html>
  #|<html lang="en">
  #|<head>
  #|<meta charset="utf-8">
  #|<meta name="viewport" content="width=device-width, initial-scale=1">
  #|<title>Wasmoon · Compiler Explorer</title>
  #|<style>
  #|:root { --line:#dbe1e9; --soft:#f4f6fa; --muted:#58677e; --accent:#434dc9; --ink:#1a263b;
  #|  --mono:ui-monospace,SFMono-Regular,Consolas,"Liberation Mono",monospace }
  #|* { box-sizing:border-box }
  #|body { margin:0; color:var(--ink); font:13px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif; display:flex; flex-direction:column; height:100dvh }
  #|button,summary,input { font:inherit; color:inherit; background:white; border:1px solid var(--line); border-radius:6px; padding:5px 9px }
  #|button,summary { cursor:pointer }
  #|button:hover,summary:hover { border-color:var(--accent) }
  #|:focus-visible { outline:2px solid var(--accent); outline-offset:1px }
  #|header { background:#172238; color:white; min-height:61px; display:flex; align-items:center; gap:17px; padding:10px 18px }
  #|.brand { display:flex; align-items:center; gap:9px; font-size:16px; letter-spacing:-.45px; font-weight:650 }
  #|.brand svg { color:#a7b6ff }
  #|#module { border-left:1px solid #485268; padding-left:17px; font:13px var(--mono); overflow:hidden; text-overflow:ellipsis; white-space:nowrap }
  #|#heading { margin-left:auto; font-size:12px; color:#c6d1e4; white-space:pre-line; text-align:right }
  #|#notice:not(:empty) { padding:8px 16px; background:#fff1cf; color:#80500d; white-space:pre-wrap; max-height:100px; overflow:auto }
  #|main { display:grid; grid-template-columns:238px minmax(0,1fr); min-height:0; flex:1 }
  #|aside { background:var(--soft); border-right:1px solid var(--line); display:flex; flex-direction:column; min-height:0 }
  #|#query { margin:16px 12px 10px; padding:8px 10px; min-width:0 }
  #|#sorting { display:flex; align-items:center; justify-content:space-between; padding:0 12px 10px; font-size:12px; color:var(--muted) }
  #|.picker { position:relative; min-width:0; font-weight:600 }
  #|.picker summary { list-style:none; display:flex; align-items:center; justify-content:space-between; gap:10px }
  #|.picker summary::-webkit-details-marker { display:none }
  #|.picker summary::after { content:""; width:6px; height:6px; border:solid currentColor; border-width:0 1.5px 1.5px 0; transform:translateY(-2px) rotate(45deg) }
  #|.picker[open] summary { border-color:var(--accent); color:var(--accent) }
  #|.picker[open] summary::after { transform:translateY(2px) rotate(225deg) }
  #|.picker [role=menu] { position:absolute; top:calc(100% + 4px); left:0; z-index:1; padding:4px; background:white; border:1px solid var(--line); border-radius:8px; box-shadow:0 6px 20px #1722381c; width:max-content; min-width:100%; max-height:40vh; overflow:auto }
  #|.picker button { display:block; width:100%; text-align:left; font-weight:400; color:var(--ink); border:0 }
  #|.picker button[aria-checked=true] { background:#e1e6ff; color:#303ba9; font-weight:600 }
  #|.picker button[aria-checked=true]::after { content:"✓"; margin-left:10px }
  #|.picker button:hover,.picker button:focus-visible { background:var(--soft); outline-offset:-2px }
  #|#sorting summary { background:transparent; font-weight:400; padding:3px; border:0 }
  #|#sorting [role=menu] { left:auto; right:0 }
  #|nav { overflow:auto; border-top:1px solid var(--line); padding:5px }
  #|nav a { display:grid; grid-template-columns:36px minmax(0,1fr) auto; padding:9px 8px; align-items:center; gap:5px; border-radius:5px; text-decoration:none; font:12px var(--mono); color:inherit }
  #|nav a:hover { background:#e8ecf4 }
  #|nav a[aria-current=true] { background:#e1e6ff; color:#303ba9; box-shadow:inset 3px 0 var(--accent) }
  #|nav a span { overflow:hidden; text-overflow:ellipsis; white-space:nowrap }
  #|nav small { font-size:11px; color:var(--muted) }
  #|article { display:flex; flex-direction:column; min-height:0; min-width:0 }
  #|#toolbar { display:flex; align-items:center; gap:10px; border-bottom:1px solid var(--line); min-height:62px; padding:10px 16px }
  #|h1 { font:600 16px var(--mono); margin:0; text-overflow:ellipsis; white-space:nowrap; overflow:hidden }
  #|#identity { flex:1; min-width:0 }
  #|#signature { color:var(--muted); font:12px var(--mono); overflow:hidden; text-overflow:ellipsis; white-space:nowrap; margin-top:5px }
  #|#size { color:var(--muted); font-size:12px; font-variant-numeric:tabular-nums }
  #|#compare[aria-pressed=true] { background:var(--accent); color:white }
  #|#panes { display:flex; overflow:auto; min-height:0; flex:1 }
  #|.pane { display:flex; flex-direction:column; flex:1; min-width:min(300px,100%); border-right:1px solid var(--line) }
  #|.pane:last-child { border-right:0 }
  #|.bar { background:#f7f9fc; display:flex; align-items:center; justify-content:space-between; border-bottom:1px solid var(--line); padding:7px 11px; font-weight:600 }
  #|.bar > button { font-weight:400; border:none; background:none; font-size:12px; color:var(--accent) }
  #|.listing { padding:10px 0 40px; overflow:auto; font:12px/1.72 var(--mono); tab-size:5; flex:1; counter-reset:line }
  #|.row { white-space:pre; min-width:100%; width:max-content; padding-right:16px; counter-increment:line }
  #|.row:before { content:counter(line); display:inline-block; width:3em; text-align:right; color:#8b99ac; margin-right:9px; padding-right:10px; border-right:1px solid #edf0f5; user-select:none; font-size:11px }
  #|.row[data-source] { cursor:pointer }
  #|.row[data-source]:before { border-right:2px solid #a6b1ee }
  #|.row.active { background:#e0e7ff; box-shadow:inset 3px 0 var(--accent) }
  #|.row.removed { background:#ffebea }
  #|.row.added { background:#dbf7e9 }
  #|.row.active:is(.added,.removed) { box-shadow:inset 3px 0 var(--accent); background:#e0e7ff }
  #|.bytes { color:var(--muted) }
  #|.op { color:#5146bf; font-weight:600 }
  #|.num { color:#0a756d }
  #|.label { color:#b24f19 }
  #|#inspector { border-top:1px solid var(--line); background:var(--soft) }
  #|#tabs { display:flex; gap:3px; padding:6px 9px; overflow:auto }
  #|#tabs button { background:transparent; border-color:transparent; white-space:nowrap; font-size:12px }
  #|#tabs button[aria-pressed=true] { background:white; border-color:var(--line); color:var(--accent) }
  #|#detail { max-height:24vh; margin:0; overflow:auto; padding:10px 18px; font:12px/1.6 var(--mono); white-space:pre-wrap; overflow-wrap:anywhere; background:white }
  #|footer { padding:6px 15px; border-top:1px solid var(--line); color:var(--muted); font-size:12px }
  #|.empty { padding:15px; color:var(--muted) }
  #|[hidden] { display:none!important }
  #|@media(max-width:850px) {
  #|  main { grid-template-columns:166px minmax(0,1fr) }
  #|  header { flex-wrap:wrap; gap:5px 12px }
  #|  #heading { text-align:left; margin-left:0; width:100%; font-size:11px }
  #|  #size,nav small:last-child { display:none }
  #|  #toolbar { padding:8px; gap:5px }
  #|}
  #|@media(max-width:560px) {
  #|  main { display:flex; flex-direction:column }
  #|  aside { flex:none; max-height:135px }
  #|  aside #query { margin:5px 10px }
  #|  #sorting { padding-bottom:2px }
  #|  nav { display:flex; min-height:48px }
  #|  nav a { flex:none; max-width:240px }
  #|  article { flex:1 }
  #|  .pane { min-width:100% }
  #|  #module { max-width:55vw }
  #|}
  #|</style>
  #|</head>
  #|<body>
  #|<header>
  #|  <div class="brand"><svg width="26" height="26" viewBox="0 0 28 28" fill="none" aria-hidden="true"><path d="M14 2a12 12 0 1 0 12 14A11 11 0 0 1 14 2" fill="currentColor"/><path d="m20 3 1.5 4L26 9l-4.5 1.5L20 15l-1.5-4.5L14 9l4.5-2Z" fill="#fff"/></svg>Wasmoon</div>
  #|  <div id="module"></div><div id="heading"></div>
  #|</header>
  #|<div id="notice" role="status"></div>
  #|<main>
  #|  <aside>
  #|    <input id="query" type="search" placeholder="Find name or index" aria-label="Find a function">
  #|    <div id="sorting"><strong id="count"></strong></div>
  #|    <nav aria-label="Functions"></nav>
  #|  </aside>
  #|  <article>
  #|    <div id="toolbar">
  #|      <div id="identity"><h1></h1><div id="signature"></div></div>
  #|      <span id="size"></span>
  #|      <button id="compare" aria-pressed="false">Compare IR</button>
  #|    </div>
  #|    <div id="panes"></div>
  #|    <div id="inspector"><div id="tabs"></div><pre id="detail" hidden></pre></div>
  #|    <footer></footer>
  #|  </article>
  #|</main>
