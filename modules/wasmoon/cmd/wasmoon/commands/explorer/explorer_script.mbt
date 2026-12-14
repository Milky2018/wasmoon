///|
let explorer_script : String =
  #|'use strict';
  #|const $ = selector => document.querySelector(selector);
  #|const data = JSON.parse($('#report').textContent);
  #|const stages = new Map(data.stages);
  #|const ir = ['milkir', 'opt-milkir'];
  #|const columns = [...new Set(['source', 'opt-milkir', 'asm', 'allocated-vcode', ...stages.keys()])]
  #|  .filter(key => stages.has(key)).slice(0, 3);
  #|let current, comparing = false;
  #|function element(tag, text, cls) {
  #|  const el = document.createElement(tag);
  #|  if (text != null) el.textContent = text;
  #|  if (cls) el.className = cls;
  #|  return el;
  #|}
  #|
  #|function navigation() {
  #|  const query = $('#query').value.trim().toLowerCase();
  #|  const key = $('#order').value;
  #|  const visible = data.functions.filter(f => f.name.toLowerCase().includes(query) ||
  #|    ('#' + f.index).includes(query));
  #|  visible.sort((a,b) => key === 'index' ? a.index - b.index : b[key] - a[key]);
  #|  $('#count').textContent = visible.length + (visible.length === 1 ? ' function' : ' functions');
  #|  const list = document.createDocumentFragment();
  #|  for (const f of visible) {
  #|    const link = element('a');
  #|    link.href = '#func-' + f.index;
  #|    link.title = f.name;
  #|    link.setAttribute('aria-current', f === current);
  #|    link.append(element('small', '#' + f.index), element('span', f.name),
  #|      element('small', f.error ? 'Failed' : f.native + ' B'));
  #|    list.append(link);
  #|  }
  #|  if (!visible.length) list.append(element('div', 'No matching functions', 'empty'));
  #|  $('nav').replaceChildren(list);
  #|}
  #|
  #|function highlight(row, line) {
  #|  const token = /(?:[$%@][\w.]+|\b(?:0x[\da-f]+|\d+)\b|\b(?:func|param|result|block|loop|if|else|end|return|call|br|[a-z0-9_]+\.[\w.]+)\b)/gi;
  #|  let start = 0;
  #|  for (const m of line.matchAll(token)) {
  #|    const cls = /^[$%@]/.test(m[0]) ? 'label' : /^\d/.test(m[0]) ? 'num' : 'op';
  #|    row.append(line.slice(start, m.index), element('span', m[0], cls));
  #|    start = m.index + m[0].length;
  #|  }
  #|  row.append(line.slice(start));
  #|}
  #|
  #|function lines(key) {
  #|  const text = current.stages[key] || '';
  #|  if (key === 'mc') return text.match(/(?:[0-9a-f]{2} ?){1,16}/gi) || [];
  #|  return text.trimEnd().split('\n');
  #|}
  #|
  #|// Compare occurrences so duplicate instructions are counted individually.
  #|function occurrences(lines) {
  #|  const counts = new Map();
  #|  for (const line of lines) counts.set(line, (counts.get(line) || 0) + 1);
  #|  return counts;
  #|}
  #|
  #|function pane(key, index, links) {
  #|  const panel = element('section', null, 'pane');
  #|  const bar = element('div', null, 'bar');
  #|  const select = element('select');
  #|  select.setAttribute('aria-label', 'Stage ' + (index + 1));
  #|  for (const [value, title] of stages) select.add(new Option(title, value));
  #|  select.value = key;
  #|  select.disabled = comparing || stages.size === 1;
  #|  select.onchange = () => { columns[index] = select.value; renderPanes(); };
  #|  const copy = element('button', 'Copy');
  #|  copy.onclick = async () => {
  #|    try {
  #|      await navigator.clipboard.writeText(current.stages[key]);
  #|      copy.textContent = 'Copied';
  #|    } catch { copy.textContent = 'Copy failed'; }
  #|    setTimeout(() => copy.textContent = 'Copy', 1500);
  #|  };
  #|  bar.append(select, copy);
  #|  const listing = element('div', null, 'listing');
  #|  panel.append(bar, listing);
  #|  if (!current.stages[key]) {
  #|    copy.disabled = true;
  #|    listing.append(element('div', current.error || 'No data for this stage', 'empty'));
  #|    return panel;
  #|  }
  #|  const other = comparing && occurrences(lines(ir[1 - index]));
  #|  let site = 0;
  #|  for (const line of lines(key)) {
  #|    const row = element('div', null, 'row');
  #|    if (key === 'code-object' || key === 'mc') row.textContent = line;
  #|    else if (key === 'asm') {
  #|      const asm = line.match(/^([a-f0-9]+)  ((?:[a-f0-9]{2} )+) +(\S+)\s*(.*)$/i);
  #|      if (asm) {
  #|        row.append(element('span', asm[1] + '  ', 'num'),
  #|          element('span', asm[2].trim().padEnd(12) + " ", 'bytes'),
  #|          element('span', asm[3].padEnd(8), 'op'), asm[4]);
  #|      } else row.textContent = line;
  #|    } else highlight(row, line);
  #|    if (other) {
  #|      if (other.get(line)) other.set(line, other.get(line) - 1);
  #|      else row.classList.add(index ? 'added' : 'removed');
  #|    }
  #|    let offset;
  #|    if (key === 'asm') {
  #|      const pc = parseInt(line, 16);
  #|      const sites = current.sites;
  #|      while (site < sites.length && pc >= sites[site][0] + sites[site][1]) site++;
  #|      if (site < sites.length && pc >= sites[site][0]) offset = String(sites[site][2]);
  #|    } else {
  #|      const tag = line.match(/^\s*(?:\(;)?@(\d+)(?:;\)|\s)/);
  #|      if (tag) offset = tag[1];
  #|    }
  #|    if (offset != null) {
  #|      row.dataset.source = offset;
  #|      row.title = 'Wasm byte offset ' + offset;
  #|      if (!links.has(offset)) links.set(offset, []);
  #|      links.get(offset).push(row);
  #|    }
  #|    listing.append(row);
  #|  }
  #|  return panel;
  #|}
  #|
  #|function renderPanes() {
  #|  const links = new Map();
  #|  const panes = $('#panes');
  #|  panes.replaceChildren(...(comparing ? ir : columns).map((key, i) => pane(key, i, links)));
  #|  panes.scrollLeft = 0;
  #|  $('#compare').setAttribute('aria-pressed', comparing);
  #|  const hint = comparing ? 'Red and green mark lines unique to each IR stage.' :
  #|    'Native offsets are relative to the unlinked function body.';
  #|  $('footer').textContent = hint + (links.size ?
  #|    ' Hover to highlight a Wasm offset. Click to align panes.' : ' No mapped offsets in this view.');
  #|  let active = [];
  #|  function focus(row, scroll) {
  #|    for (const old of active) old.classList.remove('active');
  #|    active = row ? links.get(row.dataset.source) : [];
  #|    const seen = new Set();
  #|    for (const match of active) {
  #|      const list = match.parentElement;
  #|      match.classList.add('active');
  #|      if (scroll && list !== row.parentElement && !seen.has(list)) {
  #|        list.scrollTop += match.getBoundingClientRect().top -
  #|          list.getBoundingClientRect().top - list.clientHeight / 3;
  #|        seen.add(list);
  #|      }
  #|    }
  #|  }
  #|  panes.onmouseover = e => focus(e.target.closest('[data-source]'), false);
  #|  panes.onmouseleave = () => focus(null, false);
  #|  panes.onclick = e => focus(e.target.closest('[data-source]'), true);
  #|}
  #|
  #|function metadata() {
  #|  const tabs = $('#tabs'), detail = $('#detail');
  #|  tabs.replaceChildren();
  #|  detail.hidden = true;
  #|  const object = current.stages['code-object'];
  #|  $('#inspector').hidden = !object;
  #|  if (!object) return;
  #|  for (const section of object.split(/\n  (?=(?:relocations|sources|traps|safepoints|unwind|bytes):)/).slice(1)) {
  #|    const [key, value] = section.split(/: (.*)/s);
  #|    const button = element('button', key[0].toUpperCase() + key.slice(1));
  #|    button.onclick = () => {
  #|      const hide = button.getAttribute('aria-pressed') === 'true';
  #|      for (const b of tabs.children) b.setAttribute('aria-pressed', false);
  #|      button.setAttribute('aria-pressed', !hide);
  #|      detail.hidden = hide;
  #|      detail.textContent = value;
  #|    };
  #|    tabs.append(button);
  #|  }
  #|}
  #|
  #|function navigate() {
  #|  current = data.functions.find(f => location.hash === '#func-' + f.index) || data.functions[0];
  #|  navigation();
  #|  if (!current) {
  #|    $('article').replaceChildren(element('div', 'No function bodies to display.', 'empty'));
  #|    return;
  #|  }
  #|  $('nav [aria-current=true]')?.scrollIntoView({block:'nearest', inline:'nearest'});
  #|  $('h1').textContent = '#' + current.index + '  ' + current.name;
  #|  $('#signature').textContent = current.signature;
  #|  $('#size').textContent = current.wasm + ' B Wasm  →  ' + current.native + ' B native';
  #|  metadata();
  #|  renderPanes();
  #|}
  #|$('#module').textContent = data.module.split(/[\\/]/).pop();
  #|$('#module').title = data.module;
  #|$('#heading').textContent = data.heading;
  #|$('#notice').textContent = [data.notice, ...data.errors].filter(Boolean).join('\n');
  #|$('#compare').hidden = !ir.every(key => stages.has(key));
  #|$('#compare').onclick = () => { comparing = !comparing; renderPanes(); };
  #|$('#query').oninput = navigation;
  #|$('#order').onchange = navigation;
  #|window.onhashchange = navigate;
  #|navigate();
