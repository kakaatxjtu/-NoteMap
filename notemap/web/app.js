'use strict';

const $ = (s) => document.querySelector(s);
const $$ = (s) => Array.from(document.querySelectorAll(s));

const state = {
  folders: [],
  notes: [],
  tags: [],
  collapsedFolders: new Set(),
  activeTags: new Set(),
  tagMatchMode: 'or', // 'or' | 'and'
  currentId: null,
  currentNote: null,
  dirty: false,
  saveTimer: null,
  previewTimer: null,
  settings: { theme: 'light', editorFontSize: 14, previewFontSize: 15, lineHeight: 1.8 },
  // 思维导图状态
  mapMode: false,
  mapNodes: [],
  mapSourceMode: 'synced', // 'synced' | 'auto' | 'custom'
  mapOutlineText: '',
  mapAutoAnalyzed: false,
  mapLayout: 'both', // 'right' | 'both' | 'down'
  collapsedMapNodes: new Set(),
  expandedTextNodes: new Set(),
  fullTextNodeId: null,
  selectedMapNodeId: null,
  mapSearchQuery: '',
  mapSearchMatches: [],
  mapSearchIdx: 0,
  mapUndoStack: [],
  mapRedoStack: [],
  mapLastLayout: null,
  mapZoom: 1.0,
  mapPanX: 28,
  mapPanY: 28,
  // 快照状态
  selectedSnapFile: null,
};

/* ==================== 基础 HTTP 工具与友好异常提示 ==================== */
function friendlyErrorMessage(err) {
  const raw = String((err && err.message) || err || '未知错误');
  if (raw.includes('Failed to fetch') || raw.includes('NetworkError') || raw.includes('Load failed')) {
    return '无法连接 NoteMap 本地服务，请确认 notemap.exe 正在运行';
  }
  return raw;
}

async function apiGet(url) {
  let res;
  try {
    res = await fetch(url, { headers: { Accept: 'application/json' } });
  } catch (e) {
    throw new Error(friendlyErrorMessage(e));
  }
  let data = {};
  try {
    data = await res.json();
  } catch (_) {
    throw new Error('本地服务返回数据格式异常（HTTP ' + res.status + '）');
  }
  if (!res.ok) throw new Error(data.error || ('请求失败（HTTP ' + res.status + '）'));
  return data;
}

async function apiPost(url, payload) {
  const params = new URLSearchParams();
  for (const k of Object.keys(payload || {})) {
    params.append(k, payload[k] == null ? '' : String(payload[k]));
  }
  let res;
  try {
    res = await fetch(url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded;charset=UTF-8' },
      body: params.toString(),
    });
  } catch (e) {
    throw new Error(friendlyErrorMessage(e));
  }
  let data = {};
  try {
    data = await res.json();
  } catch (_) {
    throw new Error('本地服务响应解析失败（HTTP ' + res.status + '）');
  }
  if (!res.ok) throw new Error(data.error || ('操作失败（HTTP ' + res.status + '）'));
  return data;
}

window.addEventListener('unhandledrejection', (e) => {
  e.preventDefault();
  toast('操作提示：' + friendlyErrorMessage(e.reason));
});

function toast(msg) {
  const el = $('#toast');
  el.textContent = msg;
  el.classList.remove('hidden');
  clearTimeout(el._t);
  el._t = setTimeout(() => el.classList.add('hidden'), 1900);
}

function setSaveStatus(text) {
  $('#save-status').textContent = text;
}

function escapeHtml(s) {
  return String(s || '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

/* ==================== 主题与设置 ==================== */
function applySettings(s) {
  state.settings = { ...state.settings, ...s };
  document.documentElement.setAttribute('data-theme', state.settings.theme);
  document.documentElement.style.setProperty('--editor-fs', state.settings.editorFontSize + 'px');
  document.documentElement.style.setProperty('--preview-fs', state.settings.previewFontSize + 'px');
  document.documentElement.style.setProperty('--line-height', String(state.settings.lineHeight));

  $('#range-editor-fs').value = state.settings.editorFontSize;
  $('#val-editor-fs').textContent = state.settings.editorFontSize + 'px';
  $('#range-preview-fs').value = state.settings.previewFontSize;
  $('#val-preview-fs').textContent = state.settings.previewFontSize + 'px';
  $('#range-line-height').value = state.settings.lineHeight;
  $('#val-line-height').textContent = Number(state.settings.lineHeight).toFixed(2);

  $$('.theme-card').forEach((btn) => {
    btn.classList.toggle('active', btn.dataset.themeChoice === state.settings.theme);
  });
  if (state.mapMode) renderMindMap();
}

async function loadSettings() {
  try {
    const s = await apiGet('/api/settings');
    applySettings(s);
  } catch (_) {}
}

async function persistSettings() {
  const saved = await apiPost('/api/settings', state.settings);
  applySettings(saved);
  toast('设置已保存到本机 SQLite');
}

/* ==================== 索引状态轮询 ==================== */
async function refreshIndexStats() {
  try {
    const st = await apiGet('/api/index/stats');
    const pill = $('#index-status');
    const txt = $('#index-status-text');
    pill.classList.toggle('building', !!st.building);
    if (st.building) {
      txt.textContent = '协程建索中…';
      setTimeout(refreshIndexStats, 400);
    } else if (st.ready) {
      txt.textContent = `索引就绪 · ${st.docCount} 篇 / ${st.termCount} 词项`;
    } else {
      txt.textContent = '等待索引';
    }
  } catch (_) {}
}

/* ==================== 文档树与标签 ==================== */
async function loadTree() {
  const data = await apiGet('/api/tree');
  state.folders = data.folders || [];
  state.notes = data.notes || [];
  state.tags = data.tags || [];
  renderTree();
  renderTagCloud();
  return data;
}

function getFilteredNotes() {
  if (state.activeTags.size === 0) return state.notes;
  const selected = Array.from(state.activeTags);
  return state.notes.filter((n) => {
    const nTags = n.tags || [];
    if (state.tagMatchMode === 'and') {
      return selected.every((t) => nTags.includes(t));
    }
    return selected.some((t) => nTags.includes(t));
  });
}

function renderTree() {
  const container = $('#tree');
  container.innerHTML = '';
  const visibleNotes = getFilteredNotes();
  $('#tree-count').textContent = `${visibleNotes.length} 篇`;

  const foldersByParent = {};
  state.folders.forEach((f) => {
    const p = f.parent || '';
    (foldersByParent[p] = foldersByParent[p] || []).push(f);
  });
  const notesByFolder = {};
  visibleNotes.forEach((n) => {
    const f = n.folder || '';
    (notesByFolder[f] = notesByFolder[f] || []).push(n);
  });

  const walk = (parentId, depth) => {
    (foldersByParent[parentId] || []).forEach((f) => {
      const collapsed = state.collapsedFolders.has(f.id);
      const row = document.createElement('div');
      row.className = 'tree-row folder';
      row.style.paddingLeft = (10 + depth * 14) + 'px';
      row.innerHTML =
        `<span class="tree-caret">${collapsed ? '▸' : '▾'}</span>` +
        `<span class="tree-label">${escapeHtml(f.name)}</span>` +
        `<span class="tree-ops">` +
          `<button class="tree-op" data-act="new-note" title="在此文件夹新建笔记">+</button>` +
          `<button class="tree-op" data-act="rename" title="重命名">✎</button>` +
          `<button class="tree-op del" data-act="delete" title="删除文件夹">×</button>` +
        `</span>`;
      row.onclick = (e) => {
        const act = e.target.dataset && e.target.dataset.act;
        if (act === 'new-note') {
          e.stopPropagation();
          createNewNote(f.id);
          return;
        }
        if (act === 'rename') {
          e.stopPropagation();
          const name = prompt('重命名文件夹', f.name);
          if (name && name.trim()) {
            apiPost('/api/folder/rename', { id: f.id, name: name.trim() }).then(() => {
              toast('文件夹已重命名');
              loadTree();
            });
          }
          return;
        }
        if (act === 'delete') {
          e.stopPropagation();
          if (!confirm(`删除文件夹「${f.name}」？（其下笔记将保留并移回根目录）`)) return;
          apiPost('/api/folder/delete', { id: f.id }).then(() => {
            toast('文件夹已删除');
            loadTree();
          });
          return;
        }
        if (collapsed) state.collapsedFolders.delete(f.id);
        else state.collapsedFolders.add(f.id);
        renderTree();
      };
      container.appendChild(row);
      if (!collapsed) walk(f.id, depth + 1);
    });

    (notesByFolder[parentId] || []).forEach((n) => {
      const row = document.createElement('div');
      row.className = 'tree-row' + (n.id === state.currentId ? ' active' : '');
      row.style.paddingLeft = (10 + depth * 14) + 'px';
      row.innerHTML =
        `<span class="tree-caret">•</span>` +
        `<span class="tree-label">${escapeHtml(n.title)}</span>` +
        `<span class="tree-ops">` +
          `<button class="tree-op" data-act="move" title="移动到文件夹">⇄</button>` +
          `<button class="tree-op del" data-act="delete" title="删除笔记">×</button>` +
        `</span>`;
      row.onclick = async (e) => {
        const act = e.target.dataset && e.target.dataset.act;
        if (act === 'move') {
          e.stopPropagation();
          const choices = ['0: 根目录'].concat(state.folders.map((f, i) => `${i + 1}: ${f.name}`));
          const ans = prompt('输入目标文件夹序号：\n' + choices.join('\n'), '0');
          if (ans === null) return;
          const idx = parseInt(ans, 10);
          const targetFolder = idx > 0 && idx <= state.folders.length ? state.folders[idx - 1].id : '';
          await apiPost('/api/note/move', { id: n.id, folder: targetFolder });
          toast('笔记已移动');
          loadTree();
          return;
        }
        if (act === 'delete') {
          e.stopPropagation();
          if (!confirm(`确认永久删除笔记「${n.title}」及其历史快照？`)) return;
          await apiPost('/api/note/delete', { id: n.id });
          if (state.currentId === n.id) {
            state.currentId = null;
            state.currentNote = null;
            $('#note-title').value = '';
            $('#note-title').disabled = true;
            $('#editor').value = '';
            $('#preview').innerHTML = '';
            $('#note-tags-bar').innerHTML = '';
          }
          toast('笔记已删除');
          await loadTree();
          refreshIndexStats();
          return;
        }
        openNote(n.id);
      };
      container.appendChild(row);
    });
  };
  walk('', 0);
}

function renderTagCloud() {
  const box = $('#tags');
  box.innerHTML = '';
  $('#btn-tag-mode').textContent = state.tagMatchMode === 'or' ? '或(OR)' : '且(AND)';
  $('#btn-tag-clear').classList.toggle('hidden', state.activeTags.size === 0);

  if (!state.tags.length) {
    box.innerHTML = '<span class="muted" style="font-size:11px">暂无标签</span>';
    return;
  }
  state.tags.forEach((t) => {
    const chip = document.createElement('span');
    chip.className = 'tag-chip' + (state.activeTags.has(t.name) ? ' on' : '');
    chip.innerHTML = `${escapeHtml(t.name)} <span class="cnt">${t.count}</span>`;
    chip.onclick = () => {
      if (state.activeTags.has(t.name)) state.activeTags.delete(t.name);
      else state.activeTags.add(t.name);
      renderTree();
      renderTagCloud();
    };
    box.appendChild(chip);
  });
}

function renderCurrentNoteTags() {
  const bar = $('#note-tags-bar');
  bar.innerHTML = '';
  const tags = (state.currentNote && state.currentNote.tags) || [];
  tags.forEach((t) => {
    const pill = document.createElement('span');
    pill.className = 'note-tag-pill';
    pill.innerHTML = `#${escapeHtml(t)} <button title="移除标签">×</button>`;
    pill.querySelector('button').onclick = async () => {
      await apiPost('/api/tag/toggle', { id: state.currentId, tag: t });
      await openNote(state.currentId, true);
      await loadTree();
      toast('已移除标签：' + t);
    };
    bar.appendChild(pill);
  });
}

/* ==================== 打开、编辑、实时预览与自动保存 ==================== */
async function createNewNote(folderId = '') {
  if (state.dirty) await saveNow();
  const res = await apiPost('/api/note/new', { folder: folderId, title: '未命名笔记' });
  await loadTree();
  await openNote(res.id);
  refreshIndexStats();
  toast('已新建笔记');
}

async function openNote(id, keepView = false) {
  if (state.dirty && state.currentId && state.currentId !== id) {
    await saveNow();
  }
  let note;
  try {
    note = await apiGet('/api/note?id=' + encodeURIComponent(id));
  } catch (e) {
    toast(friendlyErrorMessage(e));
    return;
  }
  if (note.error) {
    toast(note.error);
    return;
  }
  state.currentId = note.id;
  state.currentNote = note;
  state.dirty = false;
  $('#note-title').value = note.title;
  $('#note-title').disabled = false;
  $('#editor').value = note.content || '';
  updateEditorMeta(note.content || '');
  renderCurrentNoteTags();
  if (note.warning) {
    setSaveStatus('文件异常（已容错读取）');
    toast(note.warning);
  } else {
    setSaveStatus('已加载');
  }
  renderTree();
  await requestPreview(note.content || '');
  if (!keepView && state.mapMode) {
    await loadMindMap();
  }
}

function updateEditorMeta(text) {
  const lines = text.length ? text.split('\n').length : 0;
  $('#editor-meta').textContent = `${lines} 行 · ${text.length} 字`;
}

async function requestPreview(md) {
  const res = await apiPost('/api/preview', { content: md });
  $('#preview').innerHTML = res.html || '';
}

function schedulePreview(md) {
  clearTimeout(state.previewTimer);
  state.previewTimer = setTimeout(() => requestPreview(md), 120);
}

function scheduleAutoSave() {
  state.dirty = true;
  setSaveStatus('编辑中…');
  clearTimeout(state.saveTimer);
  state.saveTimer = setTimeout(saveNow, 650);
}

async function saveNow() {
  if (!state.currentId || !state.dirty) return;
  state.dirty = false;
  setSaveStatus('保存中…');
  try {
    await apiPost('/api/save', { id: state.currentId, content: $('#editor').value });
    const now = new Date();
    const hh = String(now.getHours()).padStart(2, '0');
    const mm = String(now.getMinutes()).padStart(2, '0');
    setSaveStatus(`已自动保存 ${hh}:${mm}`);
    setTimeout(refreshIndexStats, 220);
  } catch (e) {
    state.dirty = true;
    setSaveStatus('保存失败');
    toast('保存失败：' + e.message);
  }
}

function jumpToEditorLine(lineNo) {
  if (state.mapMode) toggleMapMode(false);
  const ta = $('#editor');
  const lines = ta.value.split('\n');
  const targetIdx = Math.max(0, Math.min(lines.length - 1, (lineNo || 1) - 1));
  let start = 0;
  for (let i = 0; i < targetIdx; i++) start += lines[i].length + 1;
  const end = start + lines[targetIdx].length;
  ta.focus();
  ta.setSelectionRange(start, end);
  const approxLinePx = state.settings.editorFontSize * state.settings.lineHeight;
  ta.scrollTop = Math.max(0, targetIdx * approxLinePx - 120);
}

/* ==================== 交互式思维导图 & 高清 PNG 导出 ==================== */
async function toggleMapMode(force) {
  const next = typeof force === 'boolean' ? force : !state.mapMode;
  if (next) {
    if (!state.currentId) {
      toast('请先选择一篇笔记');
      return;
    }
    if (state.dirty) await saveNow();
    state.mapMode = true;
    $('#editor-view').classList.add('hidden');
    $('#map-view').classList.remove('hidden');
    $('#btn-toggle-map').textContent = '返回编辑';
    await loadMindMap();
    fitMindMapToStage();
  } else {
    state.mapMode = false;
    $('#map-view').classList.add('hidden');
    $('#editor-view').classList.remove('hidden');
    $('#btn-toggle-map').textContent = '思维导图';
  }
}

async function loadMindMap(resetHistory = true) {
  const data = await apiGet('/api/mindmap?id=' + encodeURIComponent(state.currentId));
  state.mapNodes = data.nodes || [];
  state.mapSourceMode = data.mode || (data.autoAnalyzed ? 'auto' : 'synced');
  state.mapOutlineText = data.outline || '';
  state.mapAutoAnalyzed = state.mapSourceMode === 'auto';
  state.expandedTextNodes.clear();
  state.fullTextNodeId = null;
  if (resetHistory) {
    state.mapUndoStack = [];
    state.mapRedoStack = [];
  }
  if (state.mapNodes.length && !state.mapNodes.some((n) => n.id === state.selectedMapNodeId)) {
    state.selectedMapNodeId = state.mapNodes[0].id;
  }
  updateMapToolbarState();
  updateMapSearchMatches(false);
  renderMindMap();
}

function updateMapToolbarState() {
  $('#btn-map-undo').disabled = state.mapUndoStack.length === 0;
  $('#btn-map-redo').disabled = state.mapRedoStack.length === 0;
  const badge = $('#map-mode-badge');
  badge.classList.remove('custom', 'auto');
  if (state.mapSourceMode === 'custom') {
    badge.textContent = '已自定义 · 原文已保护';
    badge.classList.add('custom');
  } else if (state.mapSourceMode === 'auto') {
    badge.textContent = '智能分析 · 可自由修改';
    badge.classList.add('auto');
  } else {
    badge.textContent = 'Markdown 双向同步';
  }
  $('#btn-map-reset').classList.toggle('hidden', state.mapSourceMode !== 'custom');
  $('#btn-map-solidify').classList.toggle('btn-highlight', state.mapSourceMode !== 'synced');
  const truncCount = state.mapNodes.filter((n) => isNodeTruncated(n.text)).length;
  const allExpanded = truncCount > 0 && state.expandedTextNodes.size >= truncCount;
  $('#btn-map-expand-text').textContent = allExpanded ? '收起全文' : '展开全文';
}

function charVisualUnits(ch) {
  return ch.charCodeAt(0) > 255 ? 2 : 1;
}

function textVisualUnits(str) {
  let u = 0;
  for (const ch of String(str || '')) u += charVisualUnits(ch);
  return u;
}

function sliceByVisualUnits(str, maxUnits) {
  let u = 0;
  let out = '';
  for (const ch of String(str || '')) {
    const w = charVisualUnits(ch);
    if (u + w > maxUnits) break;
    out += ch;
    u += w;
  }
  return out;
}

function wrapTextByUnits(str, maxUnits = 24) {
  const lines = [];
  let cur = '';
  let u = 0;
  for (const ch of String(str || '')) {
    if (ch === '\n') {
      lines.push(cur);
      cur = '';
      u = 0;
      continue;
    }
    const w = charVisualUnits(ch);
    if (u + w > maxUnits && cur.length > 0) {
      lines.push(cur);
      cur = ch;
      u = w;
    } else {
      cur += ch;
      u += w;
    }
  }
  if (cur.length > 0 || lines.length === 0) lines.push(cur);
  return lines;
}

function isNodeTruncated(text) {
  return textVisualUnits(text) > 31;
}

function getNodeVisualSpec(node) {
  const truncated = isNodeTruncated(node.text);
  const expanded = truncated && state.expandedTextNodes.has(node.id);
  if (!expanded) {
    return {
      truncated,
      expanded: false,
      lines: [truncated ? sliceByVisualUnits(node.text, 27) : node.text],
      height: 38,
    };
  }
  const lines = wrapTextByUnits(node.text, 31);
  return {
    truncated,
    expanded: true,
    lines,
    height: Math.max(48, 22 + lines.length * 19 + 14),
  };
}

/** 支持三种布局：right（向右树）、both（左右双向放射）、down（向下组织架构），且全部兼容多行展开零重叠 */
function computeVisibleLayout(nodes) {
  const byId = new Map();
  const childrenMap = new Map();
  nodes.forEach((n) => {
    byId.set(n.id, n);
    childrenMap.set(n.id, []);
  });
  const roots = [];
  nodes.forEach((n) => {
    if (!n.parent || !byId.has(n.parent)) roots.push(n);
    else childrenMap.get(n.parent).push(n);
  });

  // 为每个一级分支分配彩虹色索引（后代继承所属分支色系）
  const branchColorMap = new Map();
  let colorSeq = 0;
  const assignColor = (node, cIdx) => {
    branchColorMap.set(node.id, cIdx);
    (childrenMap.get(node.id) || []).forEach((k) => assignColor(k, cIdx));
  };
  roots.forEach((r) => {
    branchColorMap.set(r.id, -1);
    (childrenMap.get(r.id) || []).forEach((k) => {
      assignColor(k, colorSeq % 6);
      colorSeq += 1;
    });
  });

  const visible = [];
  const pos = new Map();
  const specs = new Map();
  const boxW = 242;
  const colGap = 290;
  const vGap = 16;

  if (state.mapLayout === 'down') {
    // 布局 3：向下组织架构图（动态计算每层最大高度，多行展开也不重叠）
    const hGap = 22;
    const depthMaxH = new Map();
    const depthMap = new Map();
    const collectDepth = (node, d) => {
      visible.push(node);
      depthMap.set(node.id, d);
      const spec = getNodeVisualSpec(node);
      specs.set(node.id, spec);
      depthMaxH.set(d, Math.max(depthMaxH.get(d) || 38, spec.height));
      if (!state.collapsedMapNodes.has(node.id)) {
        (childrenMap.get(node.id) || []).forEach((k) => collectDepth(k, d + 1));
      }
    };
    roots.forEach((r) => collectDepth(r, 0));

    const depthY = new Map();
    let accY = 24;
    let d = 0;
    while (depthMaxH.has(d)) {
      depthY.set(d, accY);
      accY += depthMaxH.get(d) + 54;
      d += 1;
    }

    let cursorX = 36;
    const placeDown = (node) => {
      const spec = specs.get(node.id);
      const y = depthY.get(depthMap.get(node.id));
      const kids = state.collapsedMapNodes.has(node.id) ? [] : (childrenMap.get(node.id) || []);
      if (!kids.length) {
        const x = cursorX;
        cursorX += boxW + hGap;
        pos.set(node.id, { x, y, h: spec.height, dir: 0 });
        return x + boxW / 2;
      }
      const startX = cursorX;
      let sumCx = 0;
      kids.forEach((k) => { sumCx += placeDown(k); });
      const x = Math.max(startX, sumCx / kids.length - boxW / 2);
      if (x + boxW + hGap > cursorX) cursorX = x + boxW + hGap;
      pos.set(node.id, { x, y, h: spec.height, dir: 0 });
      return x + boxW / 2;
    };
    roots.forEach((r, idx) => {
      if (idx > 0) cursorX += 40;
      placeDown(r);
    });
    return { visible, pos, specs, childrenMap, branchColorMap, layout: 'down' };
  }

  if (state.mapLayout === 'both') {
    // 布局 2：XMind 左右双向放射布局
    let globalTopY = 0;
    const placeSide = (node, depth, dir, stateRef) => {
      visible.push(node);
      const spec = getNodeVisualSpec(node);
      specs.set(node.id, spec);
      const kids = state.collapsedMapNodes.has(node.id) ? [] : (childrenMap.get(node.id) || []);
      const x = dir * depth * colGap;
      if (!kids.length) {
        const y = stateRef.y;
        stateRef.y += spec.height + vGap;
        pos.set(node.id, { x, y, h: spec.height, dir });
        return y + spec.height / 2;
      }
      const startY = stateRef.y;
      let sumC = 0;
      kids.forEach((k) => { sumC += placeSide(k, depth + 1, dir, stateRef); });
      const y = Math.max(startY, sumC / kids.length - spec.height / 2);
      if (y + spec.height + vGap > stateRef.y) stateRef.y = y + spec.height + vGap;
      pos.set(node.id, { x, y, h: spec.height, dir });
      return y + spec.height / 2;
    };

    roots.forEach((r, rIdx) => {
      if (rIdx > 0) globalTopY += 32;
      visible.push(r);
      const rSpec = getNodeVisualSpec(r);
      specs.set(r.id, rSpec);
      const allKids = state.collapsedMapNodes.has(r.id) ? [] : (childrenMap.get(r.id) || []);
      const splitIdx = Math.ceil(allKids.length / 2);
      const rightKids = allKids.slice(0, splitIdx);
      const leftKids = allKids.slice(splitIdx);

      const rightState = { y: globalTopY };
      const leftState = { y: globalTopY };
      const rCenters = rightKids.map((k) => placeSide(k, 1, 1, rightState));
      const lCenters = leftKids.map((k) => placeSide(k, 1, -1, leftState));

      const rightH = rightState.y - globalTopY;
      const leftH = leftState.y - globalTopY;
      const maxH = Math.max(rightH, leftH, rSpec.height + vGap);

      // 垂直居中较短的一侧，视觉左右对称
      const shiftSubtreeY = (node, dy) => {
        const p = pos.get(node.id);
        if (p) p.y += dy;
        if (!state.collapsedMapNodes.has(node.id)) {
          (childrenMap.get(node.id) || []).forEach((k) => shiftSubtreeY(k, dy));
        }
      };
      if (leftKids.length && rightH > leftH) {
        const dy = (rightH - leftH) / 2;
        leftKids.forEach((k) => shiftSubtreeY(k, dy));
      } else if (rightKids.length && leftH > rightH) {
        const dy = (leftH - rightH) / 2;
        rightKids.forEach((k) => shiftSubtreeY(k, dy));
      }

      const rootY = globalTopY + Math.max(0, (maxH - vGap - rSpec.height) / 2);
      pos.set(r.id, { x: 0, y: rootY, h: rSpec.height, dir: 1 });
      globalTopY += maxH;
    });

    // 平移所有节点，使最左侧节点 x = 36
    let minX = 0;
    pos.forEach((p) => { if (p.x < minX) minX = p.x; });
    const shiftX = 36 - minX;
    pos.forEach((p) => { p.x += shiftX; });

    return { visible, pos, specs, childrenMap, branchColorMap, layout: 'both' };
  }

  // 布局 1：向右单侧树形布局
  let cursorY = 0;
  const placeRight = (node, depth) => {
    visible.push(node);
    const spec = getNodeVisualSpec(node);
    specs.set(node.id, spec);
    const kids = state.collapsedMapNodes.has(node.id) ? [] : (childrenMap.get(node.id) || []);
    if (!kids.length) {
      const y = cursorY;
      cursorY += spec.height + vGap;
      pos.set(node.id, { x: 36 + depth * colGap, y, h: spec.height, dir: 1 });
      return y + spec.height / 2;
    }
    const startY = cursorY;
    let sumCenter = 0;
    kids.forEach((k) => { sumCenter += placeRight(k, depth + 1); });
    const avgCenter = sumCenter / kids.length;
    const y = Math.max(startY, avgCenter - spec.height / 2);
    if (y + spec.height + vGap > cursorY) cursorY = y + spec.height + vGap;
    pos.set(node.id, { x: 36 + depth * colGap, y, h: spec.height, dir: 1 });
    return y + spec.height / 2;
  };

  roots.forEach((r, idx) => {
    if (idx > 0) cursorY += 24;
    placeRight(r, 0);
  });

  return { visible, pos, specs, childrenMap, branchColorMap, layout: 'right' };
}

function getThemePalette() {
  const dark = state.settings.theme === 'dark';
  return dark
    ? {
        canvasBg: '#0d1118',
        edge: '#475569',
        rootFill: '#2563eb',
        rootStroke: '#60a5fa',
        rootText: '#ffffff',
        d1Fill: '#1b2434',
        d2Fill: '#151b26',
        text: '#ecf0f8',
        selectedStroke: '#f59e0b',
        matchFill: 'rgba(245, 158, 11, 0.22)',
        matchStroke: '#fbbf24',
        dropStroke: '#4ade80',
        badgeFill: '#273042',
        badgeText: '#cbd5e1',
        rainbow: ['#60a5fa', '#34d399', '#fbbf24', '#a78bfa', '#fb7185', '#2dd4bf'],
      }
    : {
        canvasBg: '#f3f5f8',
        edge: '#b8c2d1',
        rootFill: '#2c5282',
        rootStroke: '#1e3d66',
        rootText: '#ffffff',
        d1Fill: '#ffffff',
        d2Fill: '#ffffff',
        text: '#14181f',
        selectedStroke: '#d97706',
        matchFill: '#fef9c3',
        matchStroke: '#d97706',
        dropStroke: '#16a34a',
        badgeFill: '#eef2f7',
        badgeText: '#334155',
        rainbow: ['#2563eb', '#059669', '#d97706', '#7c3aed', '#e11d48', '#0d9488'],
      };
}

function buildMindMapSvgMarkup(forExport = false, dropTargetId = null) {
  const pal = getThemePalette();
  const { visible, pos, specs, childrenMap, branchColorMap, layout } = computeVisibleLayout(state.mapNodes);
  const boxW = 242;
  const pad = 44;

  let maxX = 400;
  let maxY = 260;
  visible.forEach((n) => {
    const p = pos.get(n.id);
    maxX = Math.max(maxX, p.x + boxW);
    maxY = Math.max(maxY, p.y + p.h);
  });
  const totalW = maxX + pad * 2;
  const totalH = maxY + pad * 2;
  const matchSet = new Set(state.mapSearchMatches);

  let inner = '';
  if (forExport) {
    inner += `<rect x="0" y="0" width="${totalW}" height="${totalH}" fill="${pal.canvasBg}"/>`;
  }

  // 1. 彩虹分支贝塞尔连线（适配 right / both / down 三种布局）
  visible.forEach((n) => {
    if (!n.parent || !pos.has(n.parent)) return;
    const pp = pos.get(n.parent);
    const cp = pos.get(n.id);
    const cIdx = branchColorMap.get(n.id);
    const edgeColor = (cIdx != null && cIdx >= 0) ? pal.rainbow[cIdx] : pal.edge;
    let d = '';
    if (layout === 'down') {
      const x1 = pp.x + pad + boxW / 2;
      const y1 = pp.y + pad + pp.h;
      const x2 = cp.x + pad + boxW / 2;
      const y2 = cp.y + pad;
      const my = (y1 + y2) / 2;
      d = `M ${x1} ${y1} C ${x1} ${my}, ${x2} ${my}, ${x2} ${y2}`;
    } else if (cp.dir === -1) {
      const x1 = pp.x + pad;
      const y1 = pp.y + pad + pp.h / 2;
      const x2 = cp.x + pad + boxW;
      const y2 = cp.y + pad + cp.h / 2;
      const mx = (x1 + x2) / 2;
      d = `M ${x1} ${y1} C ${mx} ${y1}, ${mx} ${y2}, ${x2} ${y2}`;
    } else {
      const x1 = pp.x + pad + boxW;
      const y1 = pp.y + pad + pp.h / 2;
      const x2 = cp.x + pad;
      const y2 = cp.y + pad + cp.h / 2;
      const mx = (x1 + x2) / 2;
      d = `M ${x1} ${y1} C ${mx} ${y1}, ${mx} ${y2}, ${x2} ${y2}`;
    }
    inner += `<path d="${d}" fill="none" stroke="${edgeColor}" stroke-opacity="0.78" stroke-width="2"/>`;
  });

  // 2. 节点卡片（彩虹色条 + 搜索高亮 + 可点击「…」展开 + 子树折叠）
  visible.forEach((n) => {
    const p = pos.get(n.id);
    const spec = specs.get(n.id);
    const x = p.x + pad;
    const y = p.y + pad;
    const boxH = p.h;
    const isRoot = n.depth === 0;
    const cIdx = branchColorMap.get(n.id);
    const branchColor = (cIdx != null && cIdx >= 0) ? pal.rainbow[cIdx] : pal.rootStroke;
    const isSel = !forExport && n.id === state.selectedMapNodeId;
    const isMatch = !forExport && matchSet.has(n.id);
    const isDrop = !forExport && n.id === dropTargetId;

    const fill = isRoot ? pal.rootFill : (isMatch ? pal.matchFill : (n.depth === 1 ? pal.d1Fill : pal.d2Fill));
    const stroke = isDrop ? pal.dropStroke : (isSel ? pal.selectedStroke : (isMatch ? pal.matchStroke : (isRoot ? pal.rootStroke : branchColor)));
    const strokeW = (isSel || isDrop || isMatch) ? 2.5 : (n.depth <= 1 ? 1.8 : 1.2);
    const textColor = isRoot ? pal.rootText : pal.text;
    const kids = childrenMap.get(n.id) || [];
    const collapsed = state.collapsedMapNodes.has(n.id);

    inner += `<g class="mm-node" data-id="${n.id}" style="cursor:pointer">`;
    inner += `<title>${escapeHtml(n.text)}</title>`;
    inner += `<rect x="${x}" y="${y}" width="${boxW}" height="${boxH}" rx="8" fill="${fill}" stroke="${stroke}" stroke-width="${strokeW}" ${isDrop ? 'stroke-dasharray="5 3"' : ''}/>`;
    if (!isRoot) {
      inner += `<rect x="${x + 1}" y="${y + 4}" width="4" height="${boxH - 8}" rx="2" fill="${branchColor}"/>`;
    }

    if (!spec.expanded) {
      inner += `<text x="${x + 13}" y="${y + 23}" fill="${textColor}" font-family="Microsoft YaHei, PingFang SC, sans-serif" font-size="${isRoot ? 13 : 12.5}" font-weight="${n.depth <= 1 ? 700 : 500}">${escapeHtml(spec.lines[0])}</text>`;
      if (spec.truncated) {
        const pillX = x + boxW - 31;
        const pillY = y + 9;
        const pillFill = isRoot ? 'rgba(255,255,255,0.22)' : pal.badgeFill;
        const pillTxt = isRoot ? '#ffffff' : pal.badgeText;
        inner += `<g class="mm-ellipsis" data-expand="${n.id}" style="cursor:pointer">` +
          `<title>点击展开查看全部内容</title>` +
          `<rect x="${pillX}" y="${pillY}" width="24" height="20" rx="5" fill="${pillFill}" stroke="${stroke}" stroke-width="0.8"/>` +
          `<text x="${pillX + 12}" y="${pillY + 14}" text-anchor="middle" fill="${pillTxt}" font-family="Microsoft YaHei, sans-serif" font-size="12" font-weight="700">…</text>` +
        `</g>`;
      }
    } else {
      spec.lines.forEach((ln, idx) => {
        inner += `<text x="${x + 13}" y="${y + 21 + idx * 19}" fill="${textColor}" font-family="Microsoft YaHei, PingFang SC, sans-serif" font-size="${isRoot ? 12.5 : 12}" font-weight="${n.depth <= 1 ? 700 : 500}">${escapeHtml(ln)}</text>`;
      });
      if (!forExport) {
        const pillX = x + boxW - 40;
        const pillY = y + boxH - 20;
        const pillFill = isRoot ? 'rgba(255,255,255,0.22)' : pal.badgeFill;
        const pillTxt = isRoot ? '#ffffff' : pal.badgeText;
        inner += `<g class="mm-ellipsis" data-expand="${n.id}" style="cursor:pointer">` +
          `<title>点击收起为单行</title>` +
          `<rect x="${pillX}" y="${pillY}" width="32" height="15" rx="4" fill="${pillFill}"/>` +
          `<text x="${pillX + 16}" y="${pillY + 11}" text-anchor="middle" fill="${pillTxt}" font-family="Microsoft YaHei, sans-serif" font-size="9.5" font-weight="600">收起</text>` +
        `</g>`;
      }
    }

    if (kids.length > 0 && !forExport) {
      let bx = x + boxW + 1;
      let by = y + boxH / 2;
      if (layout === 'down') {
        bx = x + boxW / 2;
        by = y + boxH + 1;
      } else if (!isRoot && p.dir === -1) {
        bx = x - 1;
        by = y + boxH / 2;
      }
      const badgeLabel = collapsed ? '+' + kids.length : '−';
      inner += `<g class="mm-toggle" data-toggle="${n.id}" style="cursor:pointer">` +
        `<circle cx="${bx}" cy="${by}" r="10" fill="${pal.badgeFill}" stroke="${stroke}" stroke-width="1.3"/>` +
        `<text x="${bx}" y="${by + 3.5}" text-anchor="middle" fill="${pal.badgeText}" font-family="sans-serif" font-size="10" font-weight="700">${badgeLabel}</text>` +
      `</g>`;
    }
    inner += `</g>`;
  });

  return { inner, totalW, totalH, visible, pos, pad, boxW, branchColorMap };
}

function renderFullTextCard() {
  const card = $('#map-fulltext-card');
  if (!state.fullTextNodeId) {
    card.classList.add('hidden');
    return;
  }
  const node = state.mapNodes.find((n) => n.id === state.fullTextNodeId);
  if (!node) {
    card.classList.add('hidden');
    return;
  }
  const expanded = state.expandedTextNodes.has(node.id);
  $('#map-ft-meta').textContent = `完整内容 · 第 ${node.line} 行 · ${node.text.length} 字`;
  $('#map-ft-body').textContent = node.text;
  $('#btn-ft-toggle').textContent = expanded ? '收起节点' : '画布展开';
  card.classList.remove('hidden');
}

function renderMinimap(layoutInfo) {
  const miniSvg = $('#map-minimap-svg');
  if (!miniSvg || !layoutInfo || !layoutInfo.visible.length) return;
  const { visible, pos, pad, boxW, totalW, totalH, branchColorMap } = layoutInfo;
  const pal = getThemePalette();
  const stage = $('#map-stage').getBoundingClientRect();

  let m = '';
  visible.forEach((n) => {
    const p = pos.get(n.id);
    const cIdx = branchColorMap.get(n.id);
    const color = n.depth === 0 ? pal.rootFill : ((cIdx != null && cIdx >= 0) ? pal.rainbow[cIdx] : pal.edge);
    m += `<rect x="${p.x + pad}" y="${p.y + pad}" width="${boxW}" height="${p.h}" rx="4" fill="${color}" fill-opacity="${n.id === state.selectedMapNodeId ? 1 : 0.72}"/>`;
  });

  const vx = -state.mapPanX / state.mapZoom;
  const vy = -state.mapPanY / state.mapZoom;
  const vw = stage.width / state.mapZoom;
  const vh = stage.height / state.mapZoom;
  m += `<rect x="${vx}" y="${vy}" width="${vw}" height="${vh}" fill="rgba(44,82,130,0.14)" stroke="${pal.selectedStroke}" stroke-width="${Math.max(4, totalW / 90)}"/>`;

  miniSvg.setAttribute('viewBox', `0 0 ${totalW} ${totalH}`);
  miniSvg.innerHTML = m;
}

function renderMindMap(dropTargetId = null) {
  const svg = $('#map-svg');
  hideContextMenu();
  if (!state.mapNodes.length) {
    svg.innerHTML = `<text x="40" y="60" fill="var(--muted)" font-size="14">这篇笔记还没有标题或列表，点击「+ 新主题」或「+ 子节点」直接开始自由创建导图。</text>`;
    state.mapLastLayout = null;
    $('#map-node-bar').classList.add('hidden');
    renderFullTextCard();
    return;
  }
  const layoutInfo = buildMindMapSvgMarkup(false, dropTargetId);
  state.mapLastLayout = layoutInfo;
  svg.innerHTML = `<g id="map-viewport" transform="translate(${state.mapPanX}, ${state.mapPanY}) scale(${state.mapZoom})">${layoutInfo.inner}</g>`;
  $('#map-zoom-label').textContent = Math.round(state.mapZoom * 100) + '%';
  bindMindMapNodeEvents();
  renderFullTextCard();
  renderMinimap(layoutInfo);
  updateMapToolbarState();
  positionNodeQuickBar();
}

function positionNodeQuickBar() {
  const bar = $('#map-node-bar');
  if (!state.mapMode || !state.selectedMapNodeId || !$('#map-inline-input').classList.contains('hidden')) {
    bar.classList.add('hidden');
    return;
  }
  const stage = $('#map-stage');
  const rectEl = stage.querySelector(`.mm-node[data-id="${state.selectedMapNodeId}"] rect`);
  if (!rectEl) {
    bar.classList.add('hidden');
    return;
  }
  const sRect = stage.getBoundingClientRect();
  const nRect = rectEl.getBoundingClientRect();
  bar.classList.remove('hidden');
  const bRect = bar.getBoundingClientRect();
  let left = nRect.left - sRect.left + (nRect.width - bRect.width) / 2;
  let top = nRect.top - sRect.top - bRect.height - 8;
  if (top < 6) top = nRect.bottom - sRect.top + 8;
  left = Math.max(8, Math.min(sRect.width - bRect.width - 8, left));
  bar.style.left = left + 'px';
  bar.style.top = top + 'px';
}

function hideContextMenu() {
  const menu = $('#map-context-menu');
  if (menu) menu.classList.add('hidden');
}

function showContextMenu(nodeId, clientX, clientY) {
  state.selectedMapNodeId = nodeId;
  renderMindMap();
  const stage = $('#map-stage');
  const sRect = stage.getBoundingClientRect();
  const menu = $('#map-context-menu');
  menu.classList.remove('hidden');
  const mRect = menu.getBoundingClientRect();
  let left = clientX - sRect.left;
  let top = clientY - sRect.top;
  if (left + mRect.width > sRect.width - 8) left = sRect.width - mRect.width - 8;
  if (top + mRect.height > sRect.height - 8) top = sRect.height - mRect.height - 8;
  menu.style.left = Math.max(8, left) + 'px';
  menu.style.top = Math.max(8, top) + 'px';
}

function centerOnMapNode(nodeId) {
  if (!state.mapLastLayout || !state.mapLastLayout.pos.has(nodeId)) return;
  const stage = $('#map-stage').getBoundingClientRect();
  const p = state.mapLastLayout.pos.get(nodeId);
  const cx = p.x + state.mapLastLayout.pad + state.mapLastLayout.boxW / 2;
  const cy = p.y + state.mapLastLayout.pad + p.h / 2;
  state.mapPanX = stage.width / 2 - cx * state.mapZoom;
  state.mapPanY = stage.height / 2 - cy * state.mapZoom;
  renderMindMap();
}

function fitMindMapToStage() {
  if (!state.mapNodes.length) return;
  const stage = $('#map-stage');
  const rect = stage.getBoundingClientRect();
  const { totalW, totalH } = buildMindMapSvgMarkup(false);
  const scaleX = (rect.width - 30) / totalW;
  const scaleY = (rect.height - 30) / totalH;
  state.mapZoom = Math.max(0.35, Math.min(1.25, Math.min(scaleX, scaleY)));
  state.mapPanX = Math.max(12, (rect.width - totalW * state.mapZoom) / 2);
  state.mapPanY = Math.max(12, (rect.height - totalH * state.mapZoom) / 2);
  renderMindMap();
}

function bindMindMapNodeEvents() {
  // 点击省略号「…」/「收起」：在画布内原位展开或收起节点全部内容，并同步展示完整内容卡片
  $$('#map-svg .mm-ellipsis').forEach((el) => {
    el.addEventListener('mousedown', (e) => e.stopPropagation());
    el.addEventListener('dblclick', (e) => e.stopPropagation());
    el.addEventListener('click', (e) => {
      e.stopPropagation();
      const id = el.dataset.expand;
      state.selectedMapNodeId = id;
      if (state.expandedTextNodes.has(id)) {
        state.expandedTextNodes.delete(id);
        if (state.fullTextNodeId === id) state.fullTextNodeId = null;
      } else {
        state.expandedTextNodes.add(id);
        state.fullTextNodeId = id;
      }
      renderMindMap();
    });
  });

  // 折叠按钮
  $$('#map-svg .mm-toggle').forEach((el) => {
    el.addEventListener('mousedown', (e) => e.stopPropagation());
    el.addEventListener('click', (e) => {
      e.stopPropagation();
      const id = el.dataset.toggle;
      if (state.collapsedMapNodes.has(id)) state.collapsedMapNodes.delete(id);
      else state.collapsedMapNodes.add(id);
      renderMindMap();
    });
  });

  // 节点选中、双击改名、拖拽调整归属 (Reparent)
  $$('#map-svg .mm-node').forEach((el) => {
    el.addEventListener('click', (e) => {
      e.stopPropagation();
      state.selectedMapNodeId = el.dataset.id;
      renderMindMap();
    });

    el.addEventListener('dblclick', (e) => {
      e.stopPropagation();
      state.selectedMapNodeId = el.dataset.id;
      promptRenameMapNode();
    });

    el.addEventListener('contextmenu', (e) => {
      e.preventDefault();
      e.stopPropagation();
      showContextMenu(el.dataset.id, e.clientX, e.clientY);
    });

    el.addEventListener('mousedown', (e) => {
      if (e.button !== 0) return;
      e.stopPropagation();
      const dragId = el.dataset.id;
      const startX = e.clientX;
      const startY = e.clientY;
      let dragging = false;
      let currentTarget = null;

      const onMove = (ev) => {
        if (!dragging && Math.hypot(ev.clientX - startX, ev.clientY - startY) > 7) {
          dragging = true;
          state.selectedMapNodeId = dragId;
        }
        if (!dragging) return;
        const under = document.elementFromPoint(ev.clientX, ev.clientY);
        const targetNode = under && under.closest ? under.closest('.mm-node') : null;
        const nextTarget = targetNode && targetNode.dataset.id !== dragId ? targetNode.dataset.id : null;
        if (nextTarget !== currentTarget) {
          currentTarget = nextTarget;
          renderMindMap(currentTarget);
        }
      };

      const onUp = async () => {
        window.removeEventListener('mousemove', onMove);
        window.removeEventListener('mouseup', onUp);
        if (dragging && currentTarget) {
          await mutateMindMap('reparent', { nodeId: dragId, targetId: currentTarget });
          toast('节点已调整归属并同步 Markdown');
        } else if (dragging) {
          renderMindMap(null);
        }
      };

      window.addEventListener('mousemove', onMove);
      window.addEventListener('mouseup', onUp);
    });
  });
}

function bindMapStagePanZoom() {
  const stage = $('#map-stage');
  let panning = false;
  let sx = 0, sy = 0, origX = 0, origY = 0;

  stage.addEventListener('mousedown', (e) => {
    if (!e.target.closest('.map-context-menu')) hideContextMenu();
    if (e.target.closest('.mm-node') || e.target.closest('.map-fulltext-card') || e.target.closest('.map-minimap') || e.target.closest('.map-inline-input') || e.target.closest('.map-node-bar') || e.target.closest('.map-context-menu')) return;
    panning = true;
    sx = e.clientX;
    sy = e.clientY;
    origX = state.mapPanX;
    origY = state.mapPanY;
    stage.classList.add('panning');
  });
  window.addEventListener('mousemove', (e) => {
    if (!panning) return;
    state.mapPanX = origX + (e.clientX - sx);
    state.mapPanY = origY + (e.clientY - sy);
    const vp = $('#map-viewport');
    if (vp) vp.setAttribute('transform', `translate(${state.mapPanX}, ${state.mapPanY}) scale(${state.mapZoom})`);
    renderMinimap(state.mapLastLayout);
    positionNodeQuickBar();
  });
  window.addEventListener('mouseup', () => {
    panning = false;
    stage.classList.remove('panning');
  });

  // 小地图点击与拖拽导航
  const minimap = $('#map-minimap');
  let miniDragging = false;
  const panFromMinimap = (ev) => {
    if (!state.mapLastLayout) return;
    const mRect = minimap.getBoundingClientRect();
    const sRect = stage.getBoundingClientRect();
    const rx = Math.max(0, Math.min(1, (ev.clientX - mRect.left) / mRect.width));
    const ry = Math.max(0, Math.min(1, (ev.clientY - mRect.top) / mRect.height));
    const worldX = rx * state.mapLastLayout.totalW;
    const worldY = ry * state.mapLastLayout.totalH;
    state.mapPanX = sRect.width / 2 - worldX * state.mapZoom;
    state.mapPanY = sRect.height / 2 - worldY * state.mapZoom;
    const vp = $('#map-viewport');
    if (vp) vp.setAttribute('transform', `translate(${state.mapPanX}, ${state.mapPanY}) scale(${state.mapZoom})`);
    renderMinimap(state.mapLastLayout);
  };
  minimap.addEventListener('mousedown', (e) => {
    e.stopPropagation();
    miniDragging = true;
    panFromMinimap(e);
  });
  window.addEventListener('mousemove', (e) => { if (miniDragging) panFromMinimap(e); });
  window.addEventListener('mouseup', () => { miniDragging = false; });

  stage.addEventListener('wheel', (e) => {
    if (e.target.closest('.map-fulltext-card')) return;
    e.preventDefault();
    const factor = e.deltaY < 0 ? 1.1 : 0.9;
    state.mapZoom = Math.max(0.3, Math.min(2.5, state.mapZoom * factor));
    renderMindMap();
  }, { passive: false });
}

function pushUndoSnapshot() {
  const snap = {
    mode: state.mapSourceMode,
    text: state.mapSourceMode === 'synced' ? $('#editor').value : state.mapOutlineText,
  };
  const top = state.mapUndoStack[state.mapUndoStack.length - 1];
  if (!top || top.mode !== snap.mode || top.text !== snap.text) {
    state.mapUndoStack.push(snap);
    if (state.mapUndoStack.length > 30) state.mapUndoStack.shift();
  }
  state.mapRedoStack = [];
  updateMapToolbarState();
}

async function restoreMapHistoryEntry(entry) {
  if (entry.mode === 'custom' || entry.mode === 'auto') {
    const res = await apiPost('/api/mindmap/save_custom', { id: state.currentId, outline: entry.text });
    state.mapNodes = res.nodes || [];
    state.mapSourceMode = 'custom';
    state.mapOutlineText = res.outline || entry.text;
    state.mapAutoAnalyzed = false;
    renderMindMap();
  } else {
    $('#editor').value = entry.text;
    updateEditorMeta(entry.text);
    await apiPost('/api/save', { id: state.currentId, content: entry.text });
    await requestPreview(entry.text);
    await loadMindMap(false);
    setTimeout(refreshIndexStats, 220);
  }
}

async function undoMindMap() {
  if (!state.mapUndoStack.length) return;
  const curSnap = {
    mode: state.mapSourceMode,
    text: state.mapSourceMode === 'synced' ? $('#editor').value : state.mapOutlineText,
  };
  state.mapRedoStack.push(curSnap);
  const prevSnap = state.mapUndoStack.pop();
  await restoreMapHistoryEntry(prevSnap);
  updateMapToolbarState();
  toast('已撤销');
}

async function redoMindMap() {
  if (!state.mapRedoStack.length) return;
  const curSnap = {
    mode: state.mapSourceMode,
    text: state.mapSourceMode === 'synced' ? $('#editor').value : state.mapOutlineText,
  };
  state.mapUndoStack.push(curSnap);
  const nextSnap = state.mapRedoStack.pop();
  await restoreMapHistoryEntry(nextSnap);
  updateMapToolbarState();
  toast('已重做');
}

async function mutateMindMap(op, extra = {}) {
  if (!state.currentId) return null;
  pushUndoSnapshot();
  const prevNodes = state.mapNodes.slice();
  const wasAuto = state.mapSourceMode === 'auto';
  const res = await apiPost('/api/mindmap/mutate', { id: state.currentId, op, ...extra });
  state.mapNodes = res.nodes || [];
  state.mapSourceMode = res.mode || 'synced';
  state.mapOutlineText = res.outline || res.content || '';
  state.mapAutoAnalyzed = false;

  // 只有结构化 Markdown 双向同步模式才改写左侧正文；自定义导图模式 100% 保护原文章不被覆盖！
  if (res.syncedDoc) {
    $('#editor').value = res.content || '';
    updateEditorMeta(res.content || '');
    await requestPreview(res.content || '');
    setTimeout(refreshIndexStats, 220);
  } else if (wasAuto) {
    toast('已进入自定义导图模式：修改已独立保存至 SQLite，原文章完好保留');
  }

  let addedId = null;
  if (op === 'add_child' || op === 'add_sibling' || op === 'add_root') {
    const targetText = extra.text || '';
    const prevKeyCounts = new Map();
    prevNodes.forEach((n) => {
      const k = n.depth + '|' + n.text;
      prevKeyCounts.set(k, (prevKeyCounts.get(k) || 0) + 1);
    });
    const seenCounts = new Map();
    for (const n of state.mapNodes) {
      const k = n.depth + '|' + n.text;
      const c = (seenCounts.get(k) || 0) + 1;
      seenCounts.set(k, c);
      if (n.text === targetText && c > (prevKeyCounts.get(k) || 0)) {
        addedId = n.id;
        state.selectedMapNodeId = n.id;
        break;
      }
    }
  }
  if (state.mapNodes.length && !state.mapNodes.some((n) => n.id === state.selectedMapNodeId)) {
    state.selectedMapNodeId = state.mapNodes[0].id;
  }
  updateMapSearchMatches(false);
  renderMindMap();
  return addedId;
}

async function resetCustomMindMapAction() {
  if (!state.currentId) return;
  if (!confirm('确认清除自定义导图草稿，重新从文章原文生成导图？')) return;
  const res = await apiPost('/api/mindmap/reset', { id: state.currentId });
  state.mapNodes = res.nodes || [];
  state.mapSourceMode = res.mode || 'auto';
  state.mapOutlineText = res.outline || '';
  state.mapAutoAnalyzed = state.mapSourceMode === 'auto';
  state.mapUndoStack = [];
  state.mapRedoStack = [];
  if (state.mapNodes.length) state.selectedMapNodeId = state.mapNodes[0].id;
  renderMindMap();
  fitMindMapToStage();
  toast('已重新从文章生成思维导图');
}

async function solidifyMindMapAction() {
  if (!state.currentId) return;
  if (state.mapSourceMode !== 'synced' && !confirm('将当前导图结构写入 Markdown 笔记正文？（原文章将自动备份至历史快照）')) return;
  pushUndoSnapshot();
  const res = await apiPost('/api/mindmap/solidify', { id: state.currentId });
  state.mapNodes = res.nodes || [];
  state.mapSourceMode = 'synced';
  state.mapOutlineText = res.content || '';
  state.mapAutoAnalyzed = false;
  $('#editor').value = res.content || '';
  updateEditorMeta(res.content || '');
  await requestPreview(res.content || '');
  renderMindMap();
  setTimeout(refreshIndexStats, 220);
  toast('已写入标准 Markdown 大纲（原文已自动备份至历史快照）');
}

/** 多行画布就地内联编辑（支持长文本换行编辑，Enter 保存，Esc 取消） */
function startInlineEditNode(nodeId) {
  const targetId = nodeId || state.selectedMapNodeId;
  const node = state.mapNodes.find((n) => n.id === targetId);
  if (!node) return toast('请先选中一个节点');
  const stage = $('#map-stage');
  const g = stage.querySelector(`.mm-node[data-id="${targetId}"] rect`);
  const input = $('#map-inline-input');
  if (!g) return;

  hideContextMenu();
  $('#map-node-bar').classList.add('hidden');
  const sRect = stage.getBoundingClientRect();
  const nRect = g.getBoundingClientRect();
  const w = Math.max(260, Math.min(440, nRect.width + 64));
  let left = nRect.left - sRect.left;
  let top = nRect.top - sRect.top;
  if (left + w > sRect.width - 12) left = Math.max(8, sRect.width - w - 12);
  if (top + 110 > sRect.height - 12) top = Math.max(8, sRect.height - 120);
  input.style.left = Math.max(8, left) + 'px';
  input.style.top = Math.max(8, top) + 'px';
  input.style.width = w + 'px';
  input.value = node.text;
  input.classList.remove('hidden');
  input.focus();
  input.select();

  let done = false;
  const cleanup = () => {
    input.classList.add('hidden');
    input.onkeydown = null;
    input.onblur = null;
    positionNodeQuickBar();
  };
  const commit = async () => {
    if (done) return;
    done = true;
    const val = input.value.replace(/\r?\n+/g, ' ').trim();
    cleanup();
    if (val && val !== node.text) {
      await mutateMindMap('rename', { nodeId: node.id, text: val });
      toast('节点内容已保存');
    }
  };
  input.onkeydown = (e) => {
    e.stopPropagation();
    if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); commit(); }
    else if (e.key === 'Escape') { done = true; cleanup(); }
  };
  input.onblur = commit;
}

function promptRenameMapNode() {
  startInlineEditNode(state.selectedMapNodeId);
}

async function addRootInline() {
  const newId = await mutateMindMap('add_root', { text: '新独立主题' });
  if (newId) setTimeout(() => startInlineEditNode(newId), 30);
}

async function addChildInline() {
  const parentId = state.selectedMapNodeId || (state.mapNodes[0] ? state.mapNodes[0].id : '');
  const newId = await mutateMindMap('add_child', { nodeId: parentId, text: '新分支节点' });
  if (newId) setTimeout(() => startInlineEditNode(newId), 30);
}

async function addSiblingInline() {
  const cur = state.mapNodes.find((n) => n.id === state.selectedMapNodeId);
  if (!cur) return toast('请先选中一个节点');
  if (cur.depth === 0) return addChildInline();
  const newId = await mutateMindMap('add_sibling', { nodeId: cur.id, text: '新同级节点' });
  if (newId) setTimeout(() => startInlineEditNode(newId), 30);
}

function updateMapSearchMatches(autoCenter = true) {
  const q = state.mapSearchQuery.trim().toLowerCase();
  if (!q) {
    state.mapSearchMatches = [];
    state.mapSearchIdx = 0;
    $('#map-search-count').textContent = '';
    return;
  }
  state.mapSearchMatches = state.mapNodes
    .filter((n) => n.text.toLowerCase().includes(q))
    .map((n) => n.id);
  if (state.mapSearchMatches.length) {
    state.mapSearchIdx = state.mapSearchIdx % state.mapSearchMatches.length;
    const hitId = state.mapSearchMatches[state.mapSearchIdx];
    $('#map-search-count').textContent = `${state.mapSearchIdx + 1}/${state.mapSearchMatches.length}`;
    if (autoCenter) {
      state.selectedMapNodeId = hitId;
      state.collapsedMapNodes.clear();
      renderMindMap();
      centerOnMapNode(hitId);
    }
  } else {
    $('#map-search-count').textContent = '0/0';
  }
}

function navigateMapFocus(key) {
  if (!state.mapNodes.length || !state.selectedMapNodeId) return;
  const cur = state.mapNodes.find((n) => n.id === state.selectedMapNodeId);
  if (!cur) return;
  const kids = state.mapNodes.filter((n) => n.parent === cur.id);
  const siblings = state.mapNodes.filter((n) => n.parent === cur.parent);
  let nextId = null;

  if (key === 'ArrowRight') {
    if (kids.length) {
      state.collapsedMapNodes.delete(cur.id);
      nextId = kids[0].id;
    }
  } else if (key === 'ArrowLeft') {
    if (cur.parent) nextId = cur.parent;
  } else if (key === 'ArrowUp' || key === 'ArrowDown') {
    const idx = siblings.findIndex((s) => s.id === cur.id);
    if (idx >= 0) {
      const targetIdx = key === 'ArrowUp' ? Math.max(0, idx - 1) : Math.min(siblings.length - 1, idx + 1);
      nextId = siblings[targetIdx].id;
    }
  }
  if (nextId && nextId !== state.selectedMapNodeId) {
    state.selectedMapNodeId = nextId;
    renderMindMap();
  }
}

function exportMindMapSvg() {
  if (!state.mapNodes.length) return toast('当前没有可导出的导图节点');
  const { inner, totalW, totalH } = buildMindMapSvgMarkup(true);
  const svgStr = `<?xml version="1.0" encoding="UTF-8"?>\n<svg xmlns="http://www.w3.org/2000/svg" width="${totalW}" height="${totalH}" viewBox="0 0 ${totalW} ${totalH}">${inner}</svg>`;
  const blob = new Blob([svgStr], { type: 'image/svg+xml;charset=utf-8' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  const safeTitle = (state.currentNote ? state.currentNote.title : 'notemap').replace(/[\\/:*?"<>|]/g, '_');
  a.download = `${safeTitle}-mindmap.svg`;
  a.href = url;
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
  toast('无损矢量 SVG 导图已导出');
}

function exportMindMapPng() {
  if (!state.mapNodes.length) return toast('当前没有可导出的导图节点');
  const { inner, totalW, totalH } = buildMindMapSvgMarkup(true);
  const svgStr = `<svg xmlns="http://www.w3.org/2000/svg" width="${totalW}" height="${totalH}" viewBox="0 0 ${totalW} ${totalH}">${inner}</svg>`;
  const blob = new Blob([svgStr], { type: 'image/svg+xml;charset=utf-8' });
  const url = URL.createObjectURL(blob);
  const img = new Image();
  img.onload = () => {
    const scale = 2; // 2x 高清导出
    const canvas = document.createElement('canvas');
    canvas.width = Math.ceil(totalW * scale);
    canvas.height = Math.ceil(totalH * scale);
    const ctx = canvas.getContext('2d');
    ctx.scale(scale, scale);
    ctx.drawImage(img, 0, 0);
    URL.revokeObjectURL(url);
    const a = document.createElement('a');
    const safeTitle = (state.currentNote ? state.currentNote.title : 'notemap').replace(/[\\/:*?"<>|]/g, '_');
    a.download = `${safeTitle}-mindmap.png`;
    a.href = canvas.toDataURL('image/png');
    a.click();
    toast('高清 PNG 导图已导出');
  };
  img.onerror = () => {
    URL.revokeObjectURL(url);
    toast('导出 PNG 失败');
  };
  img.src = url;
}

/* ==================== 弹窗通用控制 ==================== */
function openModal(id) { $('#' + id).classList.remove('hidden'); }
function closeModal(id) { $('#' + id).classList.add('hidden'); }

/* ==================== 全文检索与性能压测 ==================== */
let modalSearchTimer = null;
async function executeModalSearch() {
  const q = $('#modal-search-input').value.trim();
  const mode = document.querySelector('input[name="search-mode"]:checked').value;
  const box = $('#modal-search-results');
  if (!q) {
    $('#search-meta').textContent = '输入关键词即时检索，优先命中标题与高相关段落';
    box.innerHTML = '';
    return;
  }
  const data = await apiGet(`/api/search?q=${encodeURIComponent(q)}&mode=${mode}`);
  const modeLabel = data.mode === 'inverted' ? '自研倒排索引' : '线性遍历对照';
  $('#search-meta').textContent = `${modeLabel} · 耗时 ${data.elapsedMs} ms · 共命中 ${data.hits.length} 篇`;
  box.innerHTML = '';
  if (!data.hits.length) {
    box.innerHTML = '<div style="padding:16px 6px" class="muted">没有找到匹配的笔记</div>';
    return;
  }
  data.hits.forEach((h) => {
    const el = document.createElement('div');
    el.className = 'hit-item';
    el.innerHTML =
      `<div class="hit-top">` +
        `<span class="hit-title">${escapeHtml(h.title)}</span>` +
        `<span class="hit-badge">相关度 ${h.score} · 第 ${h.line} 行</span>` +
      `</div>` +
      `<div class="hit-snippet">${highlightTerms(h.snippet, q, h.terms || [])}</div>`;
    el.onclick = async () => {
      closeModal('search-modal');
      await openNote(h.id);
      jumpToEditorLine(h.line);
      toast(`已定位至第 ${h.line} 行`);
    };
    box.appendChild(el);
  });
}

function highlightTerms(text, query, terms) {
  let html = escapeHtml(text);
  const words = [query].concat(terms).filter((w) => w && w.length >= 1);
  const uniq = Array.from(new Set(words)).sort((a, b) => b.length - a.length);
  uniq.slice(0, 6).forEach((w) => {
    const safe = escapeHtml(w).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    try {
      html = html.replace(new RegExp(safe, 'gi'), (m) => `<mark>${m}</mark>`);
    } catch (_) {}
  });
  return html;
}

async function runBenchmarkUI() {
  const count = $('#bench-count').value;
  const out = $('#bench-result');
  out.innerHTML = '正在仓颉后端生成仿真文档并运行倒排索引 vs 线性扫描对比…';
  const r = await apiGet('/api/benchmark?count=' + encodeURIComponent(count));
  const maxMs = Math.max(Number(r.invertedTotalMs), Number(r.linearTotalMs), 0.01);
  const invPct = Math.max(4, Math.round((Number(r.invertedTotalMs) / maxMs) * 100));
  const linPct = Math.max(4, Math.round((Number(r.linearTotalMs) / maxMs) * 100));
  out.innerHTML =
    `<div class="bench-grid">` +
      `<div class="bench-stat"><div class="k">建索引耗时 (${r.docCount}篇)</div><div class="v">${r.indexBuildMs} ms</div></div>` +
      `<div class="bench-stat"><div class="k">倒排平均耗时</div><div class="v accent">${r.invertedAvgMs} ms</div></div>` +
      `<div class="bench-stat"><div class="k">线性平均耗时</div><div class="v">${r.linearAvgMs} ms</div></div>` +
      `<div class="bench-stat"><div class="k">检索加速比</div><div class="v accent">${r.speedup}x</div></div>` +
    `</div>` +
    `<div class="bench-bars">` +
      `<div class="bar-row"><span class="bar-label">倒排 (${r.invertedTotalMs}ms)</span><div class="bar-track"><div class="bar-fill inv" style="width:${invPct}%"></div></div></div>` +
      `<div class="bar-row"><span class="bar-label">线性 (${r.linearTotalMs}ms)</span><div class="bar-track"><div class="bar-fill lin" style="width:${linPct}%"></div></div></div>` +
    `</div>` +
    `<div class="muted" style="margin-top:6px;font-size:11px">词典词项总数：${r.termCount} · 查询组数：${r.queryCount} · 倒排总命中：${r.invertedHits} / 线性总命中：${r.linearHits}</div>`;
}

/* ==================== 历史快照（最多 5 份） ==================== */
async function openSnapshotsModal() {
  if (!state.currentId) return toast('请先选择一篇笔记');
  if (state.dirty) await saveNow();
  const data = await apiGet('/api/snapshots?id=' + encodeURIComponent(state.currentId));
  const list = $('#snap-list');
  list.innerHTML = '';
  state.selectedSnapFile = null;
  $('#snap-preview-title').textContent = '选择左侧一份历史版本查看内容';
  $('#snap-preview-content').textContent = '';
  $('#btn-snap-restore').disabled = true;

  const items = data.items || [];
  if (!items.length) {
    list.innerHTML = '<div class="muted" style="padding:12px">暂无历史快照：编辑并自动保存修改后将自动记录，每篇最多保留 5 份。</div>';
  } else {
    items.forEach((s, idx) => {
      const el = document.createElement('div');
      el.className = 'snap-item';
      const niceTime = s.stamp.replace('T', ' ').slice(0, 19);
      el.innerHTML =
        `<div class="snap-stamp">#${idx + 1} · ${escapeHtml(niceTime)}</div>` +
        `<div class="snap-summary">${s.size} 字节 · ${escapeHtml(s.summary)}</div>`;
      el.onclick = async () => {
        $$('#snap-list .snap-item').forEach((x) => x.classList.remove('active'));
        el.classList.add('active');
        state.selectedSnapFile = s.file;
        const res = await apiGet(`/api/snapshot/content?id=${encodeURIComponent(state.currentId)}&file=${encodeURIComponent(s.file)}`);
        $('#snap-preview-title').textContent = `快照预览：${niceTime}`;
        $('#snap-preview-content').textContent = res.content || '';
        $('#btn-snap-restore').disabled = false;
      };
      list.appendChild(el);
    });
  }
  openModal('snap-modal');
}

/* ==================== 事件绑定 ==================== */
function bindAllEvents() {
  // 侧边栏操作
  $('#btn-new-note').onclick = () => createNewNote('');
  $('#btn-new-folder').onclick = async () => {
    const name = prompt('请输入新文件夹名称', '新文件夹');
    if (!name || !name.trim()) return;
    await apiPost('/api/folder/new', { parent: '', name: name.trim() });
    await loadTree();
    toast('已新建文件夹');
  };
  $('#btn-tag-mode').onclick = () => {
    state.tagMatchMode = state.tagMatchMode === 'or' ? 'and' : 'or';
    renderTree();
    renderTagCloud();
  };
  $('#btn-tag-clear').onclick = () => {
    state.activeTags.clear();
    renderTree();
    renderTagCloud();
  };
  $('#btn-theme-quick').onclick = async () => {
    const nextTheme = state.settings.theme === 'light' ? 'dark' : 'light';
    applySettings({ theme: nextTheme });
    await persistSettings();
  };
  $('#btn-settings').onclick = () => openModal('settings-modal');

  // 顶部操作
  $('#note-title').addEventListener('change', async (e) => {
    if (!state.currentId) return;
    const t = e.target.value.trim();
    if (!t) return;
    await apiPost('/api/note/rename', { id: state.currentId, title: t });
    if (state.currentNote) state.currentNote.title = t;
    await loadTree();
    toast('标题已更新');
  });
  $('#btn-add-tag').onclick = async () => {
    if (!state.currentId) return toast('请先选择一篇笔记');
    const tag = prompt('输入标签名（若该笔记已有此标签则移除）', '');
    if (!tag || !tag.trim()) return;
    await apiPost('/api/tag/toggle', { id: state.currentId, tag: tag.trim() });
    await openNote(state.currentId, true);
    await loadTree();
    toast('标签已更新');
  };
  $('#btn-snapshots').onclick = openSnapshotsModal;
  $('#btn-toggle-map').onclick = () => toggleMapMode();
  $('#btn-bench').onclick = () => {
    openModal('search-modal');
    runBenchmarkUI();
  };

  // 编辑器事件
  const editor = $('#editor');
  editor.addEventListener('input', (e) => {
    updateEditorMeta(e.target.value);
    schedulePreview(e.target.value);
    scheduleAutoSave();
  });
  editor.addEventListener('keydown', (e) => {
    if (e.key === 'Tab') {
      e.preventDefault();
      const s = editor.selectionStart;
      const end = editor.selectionEnd;
      editor.value = editor.value.slice(0, s) + '  ' + editor.value.slice(end);
      editor.selectionStart = editor.selectionEnd = s + 2;
      schedulePreview(editor.value);
      scheduleAutoSave();
    }
  });

  // 思维导图工具栏
  $('#btn-map-back').onclick = () => toggleMapMode(false);
  $('#btn-map-undo').onclick = undoMindMap;
  $('#btn-map-redo').onclick = redoMindMap;
  $('#btn-map-add-child').onclick = addChildInline;
  $('#btn-map-add-sib').onclick = addSiblingInline;
  $('#btn-map-add-root').onclick = addRootInline;
  $('#btn-map-rename').onclick = promptRenameMapNode;
  $('#btn-map-delete').onclick = async () => {
    const cur = state.mapNodes.find((n) => n.id === state.selectedMapNodeId);
    if (!cur) return toast('请先选中一个节点');
    await mutateMindMap('delete', { nodeId: cur.id });
    toast('已删除节点（Ctrl+Z 可撤销）');
  };
  $('#btn-map-jump').onclick = () => {
    const cur = state.mapNodes.find((n) => n.id === state.selectedMapNodeId);
    if (!cur) return toast('请先选中一个节点');
    jumpToEditorLine(cur.line);
    toast(`已定位至第 ${cur.line} 行`);
  };
  $('#btn-map-solidify').onclick = solidifyMindMapAction;
  $('#btn-map-reset').onclick = resetCustomMindMapAction;

  // 统一执行悬浮条 & 右键菜单的节点操作
  const runNodeAction = async (act) => {
    hideContextMenu();
    const cur = state.mapNodes.find((n) => n.id === state.selectedMapNodeId);
    if (act === 'add_root') return addRootInline();
    if (!cur) return toast('请先选中一个节点');
    if (act === 'add_child') return addChildInline();
    if (act === 'add_sibling') return addSiblingInline();
    if (act === 'rename') return startInlineEditNode(cur.id);
    if (act === 'delete') {
      await mutateMindMap('delete', { nodeId: cur.id });
      toast('已删除节点（Ctrl+Z 可撤销）');
      return;
    }
    if (act === 'move_up' || act === 'move_down' || act === 'promote' || act === 'demote') {
      await mutateMindMap(act, { nodeId: cur.id });
      const labelMap = { move_up: '已上移', move_down: '已下移', promote: '已提升层级', demote: '已降为上一兄弟子节点' };
      toast(labelMap[act]);
      return;
    }
    if (act === 'toggle_full') {
      if (state.expandedTextNodes.has(cur.id)) {
        state.expandedTextNodes.delete(cur.id);
        if (state.fullTextNodeId === cur.id) state.fullTextNodeId = null;
      } else {
        state.expandedTextNodes.add(cur.id);
        state.fullTextNodeId = cur.id;
      }
      renderMindMap();
      return;
    }
    if (act === 'jump') {
      jumpToEditorLine(cur.line);
      toast(`已定位至第 ${cur.line} 行`);
    }
  };
  $$('#map-node-bar [data-nb]').forEach((btn) => {
    btn.onclick = (e) => { e.stopPropagation(); runNodeAction(btn.dataset.nb); };
  });
  $$('#map-context-menu [data-cm]').forEach((btn) => {
    btn.onclick = (e) => { e.stopPropagation(); runNodeAction(btn.dataset.cm); };
  });
  $('#map-layout-select').onchange = (e) => {
    state.mapLayout = e.target.value;
    renderMindMap();
    fitMindMapToStage();
  };
  $('#map-search-input').addEventListener('input', (e) => {
    state.mapSearchQuery = e.target.value;
    state.mapSearchIdx = 0;
    updateMapSearchMatches(true);
    if (!state.mapSearchMatches.length) renderMindMap();
  });
  $('#map-search-input').addEventListener('keydown', (e) => {
    e.stopPropagation();
    if (e.key === 'Enter' && state.mapSearchMatches.length) {
      e.preventDefault();
      state.mapSearchIdx = (state.mapSearchIdx + 1) % state.mapSearchMatches.length;
      updateMapSearchMatches(true);
    }
  });
  $('#btn-map-expand-text').onclick = () => {
    const truncIds = state.mapNodes.filter((n) => isNodeTruncated(n.text)).map((n) => n.id);
    if (!truncIds.length) return toast('当前没有被省略的长节点');
    if (state.expandedTextNodes.size >= truncIds.length) {
      state.expandedTextNodes.clear();
      toast('已收起全部节点为单行');
    } else {
      truncIds.forEach((id) => state.expandedTextNodes.add(id));
      toast(`已展开全部 ${truncIds.length} 个长节点`);
    }
    renderMindMap();
    fitMindMapToStage();
  };
  $('#btn-map-expand').onclick = () => { state.collapsedMapNodes.clear(); renderMindMap(); };
  $('#btn-map-collapse').onclick = () => {
    state.collapsedMapNodes.clear();
    state.mapNodes.forEach((n) => { if (n.depth >= 1 && n.childCount > 0) state.collapsedMapNodes.add(n.id); });
    renderMindMap();
  };
  $('#btn-map-zoom-in').onclick = () => { state.mapZoom = Math.min(2.5, state.mapZoom * 1.15); renderMindMap(); };
  $('#btn-map-zoom-out').onclick = () => { state.mapZoom = Math.max(0.3, state.mapZoom * 0.85); renderMindMap(); };
  $('#btn-map-fit').onclick = fitMindMapToStage;
  $('#btn-map-svg').onclick = exportMindMapSvg;
  $('#btn-map-png').onclick = exportMindMapPng;
  $('#btn-ft-close').onclick = () => { state.fullTextNodeId = null; renderFullTextCard(); };
  $('#btn-ft-toggle').onclick = () => {
    if (!state.fullTextNodeId) return;
    if (state.expandedTextNodes.has(state.fullTextNodeId)) state.expandedTextNodes.delete(state.fullTextNodeId);
    else state.expandedTextNodes.add(state.fullTextNodeId);
    renderMindMap();
  };
  $('#btn-ft-copy').onclick = async () => {
    const node = state.mapNodes.find((n) => n.id === state.fullTextNodeId);
    if (!node) return;
    try {
      await navigator.clipboard.writeText(node.text);
      toast('已复制完整内容');
    } catch (_) {
      toast('请手动选中浮卡文字复制');
    }
  };
  $('#btn-ft-jump').onclick = () => {
    const node = state.mapNodes.find((n) => n.id === state.fullTextNodeId);
    if (!node) return;
    jumpToEditorLine(node.line);
    toast(`已定位至第 ${node.line} 行`);
  };
  bindMapStagePanZoom();

  // 检索弹窗
  $('#btn-open-search').onclick = () => {
    openModal('search-modal');
    setTimeout(() => $('#modal-search-input').focus(), 40);
  };
  $('#modal-search-input').addEventListener('input', () => {
    clearTimeout(modalSearchTimer);
    modalSearchTimer = setTimeout(executeModalSearch, 150);
  });
  $$('input[name="search-mode"]').forEach((r) => r.addEventListener('change', executeModalSearch));
  $('#btn-rebuild-index').onclick = async () => {
    const st = await apiPost('/api/index/rebuild', {});
    toast(`倒排索引重建完成：${st.docCount} 篇 / ${st.termCount} 词项 (${st.buildMs} ms)`);
    refreshIndexStats();
    executeModalSearch();
  };
  $('#btn-run-bench').onclick = runBenchmarkUI;

  // 快照恢复
  $('#btn-snap-restore').onclick = async () => {
    if (!state.currentId || !state.selectedSnapFile) return;
    if (!confirm('确认恢复到此历史快照？（恢复前会自动将当前正文备份为新快照）')) return;
    const res = await apiPost('/api/snapshot/restore', { id: state.currentId, file: state.selectedSnapFile });
    $('#editor').value = res.content || '';
    updateEditorMeta(res.content || '');
    await requestPreview(res.content || '');
    closeModal('snap-modal');
    toast('已从历史快照恢复');
  };

  // 设置面板
  $$('.theme-card').forEach((btn) => {
    btn.onclick = () => applySettings({ theme: btn.dataset.themeChoice });
  });
  $('#range-editor-fs').oninput = (e) => applySettings({ editorFontSize: Number(e.target.value) });
  $('#range-preview-fs').oninput = (e) => applySettings({ previewFontSize: Number(e.target.value) });
  $('#range-line-height').oninput = (e) => applySettings({ lineHeight: Number(e.target.value) });
  $('#btn-save-settings').onclick = async () => {
    await persistSettings();
    closeModal('settings-modal');
  };

  // 弹窗关闭
  $$('[data-close]').forEach((el) => {
    el.onclick = () => closeModal(el.dataset.close);
  });

  // 全局与导图快捷键
  document.addEventListener('keydown', (e) => {
    const activeTag = document.activeElement && document.activeElement.tagName;
    const inEditable = activeTag === 'INPUT' || activeTag === 'TEXTAREA' || activeTag === 'SELECT';

    if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 's') {
      e.preventDefault();
      saveNow();
      return;
    }
    if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'k') {
      e.preventDefault();
      openModal('search-modal');
      setTimeout(() => $('#modal-search-input').focus(), 40);
      return;
    }
    if (e.key === 'Escape') {
      closeModal('search-modal');
      closeModal('snap-modal');
      closeModal('settings-modal');
      if (state.fullTextNodeId) { state.fullTextNodeId = null; renderFullTextCard(); }
      return;
    }
    // 思维导图专属快捷键（焦点不在输入框时生效）
    if (state.mapMode && !inEditable) {
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'z') {
        e.preventDefault();
        if (e.shiftKey) redoMindMap();
        else undoMindMap();
      } else if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'y') {
        e.preventDefault();
        redoMindMap();
      } else if (e.key === 'Tab') {
        e.preventDefault();
        addChildInline();
      } else if (e.key === 'Enter') {
        e.preventDefault();
        addSiblingInline();
      } else if (e.key === 'F2') {
        e.preventDefault();
        startInlineEditNode(state.selectedMapNodeId);
      } else if (e.key === 'Delete' || e.key === 'Backspace') {
        e.preventDefault();
        const cur = state.mapNodes.find((n) => n.id === state.selectedMapNodeId);
        if (cur) {
          mutateMindMap('delete', { nodeId: cur.id }).then(() => toast('已删除节点（Ctrl+Z 可撤销）'));
        }
      } else if (e.key.startsWith('Arrow')) {
        e.preventDefault();
        navigateMapFocus(e.key);
      }
    }
  });

  window.addEventListener('beforeunload', () => {
    if (state.dirty) saveNow();
  });
}

/* ==================== 启动入口 ==================== */
(async function bootstrap() {
  bindAllEvents();
  await loadSettings();
  const data = await loadTree();
  refreshIndexStats();
  if (data.notes && data.notes.length) {
    await openNote(data.notes[0].id);
  }
})();
