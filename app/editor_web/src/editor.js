import { Editor, Extension, Mark, Node, mergeAttributes } from '@tiptap/core'
import { StarterKit } from '@tiptap/starter-kit'
import { Image } from '@tiptap/extension-image'
import { Placeholder } from '@tiptap/extension-placeholder'
import { Table } from '@tiptap/extension-table'
import { TableRow } from '@tiptap/extension-table-row'
import { TableCell } from '@tiptap/extension-table-cell'
import { TableHeader } from '@tiptap/extension-table-header'
import { TaskList } from '@tiptap/extension-task-list'
import { TaskItem } from '@tiptap/extension-task-item'
import { closeHistory } from '@tiptap/pm/history'
import { TableMap, selectedRect, addRowAfter, addColumnAfter, deleteRow, deleteColumn } from '@tiptap/pm/tables'
import { Selection, TextSelection } from '@tiptap/pm/state'
import { miniMapExtension, readOutline } from './mini_map.js'
import { imageNodeView, hideImageActionPopover } from './image_node_view.js'
import { videoNodeView } from './video_node_view.js'
import { showContextMenu, hideContextMenu } from './context_menu.js'
import { looksLikeMarkdown, markdownToEditorHtml, sanitizePastedHtmlTables } from './markdown_paste.js'

let scanBookmark = null
let commentBookmark = null
let contextMenuBookmark = null
let formatBookmark = null
let lastFormatSelection = null
let lastCaretBookmark = null
let resumeCaretState = null
let resumeScrollState = null
let resumeScrollLock = null
let initialRestoreLock = null
let positionIdleTimer = null
let lastEmittedPositionKey = ''
let applyingResumeScroll = false
let lastObservedScrollY = 0
let lastObservedViewportH = 0
let preExpandViewport = null
let lastViewportExpandAt = 0
let hiddenScrollSnapshot = null
let editorBlurred = false
let lastScrollY = 0
let scrollRaf = null
let annotationsEnabled = true
let contextMenuEnabled = true
let touchSelectionTimer = null
let touchPointerActive = false
let lastTouchActivityAt = 0
let commentPreviews = Object.create(null)
let pointerSelecting = false
let bubbleRaf = null
let activeBubbleCommentId = null
let activeBubbleCommentIds = []
let tooltipTimer = null
let activeTooltipId = null
let bubbleVisible = false
let domComposing = false
let pendingUpdateAfterComposition = false
let pendingStateAfterComposition = false
let lastUpdatePostAt = 0
let updateEmitTimer = null
let lastPostedStateJson = ''
let lastEmittedComposing = false

const COMMENT_ID_RE = /^[0-9a-f-]{36}$/i

function parseCommentIds(raw) {
  if (!raw || typeof raw !== 'string') return []
  const out = []
  const seen = new Set()
  for (const part of raw.split(',')) {
    const id = part.trim()
    if (COMMENT_ID_RE.test(id) && !seen.has(id)) {
      seen.add(id)
      out.push(id)
    }
  }
  return out
}

function serializeCommentIds(ids) {
  if (!Array.isArray(ids) || !ids.length) return null
  const out = []
  const seen = new Set()
  for (const raw of ids) {
    const id = String(raw || '').trim()
    if (COMMENT_ID_RE.test(id) && !seen.has(id)) {
      seen.add(id)
      out.push(id)
    }
  }
  return out.length ? out.join(',') : null
}

function setEditorBlurred(blurred) {
  const next = Boolean(blurred)
  const ds = document?.documentElement?.dataset
  const target = next ? 'true' : 'false'
  if (editorBlurred === next && (!ds || ds.editorBlurred === target)) return
  editorBlurred = next
  if (ds && ds.editorBlurred !== target) {
    ds.editorBlurred = target
  }
}

function isDocumentEmpty(doc) {
  if (!doc) return true
  if (doc.childCount === 0) return true
  if (doc.childCount > 1) return false
  const first = doc.firstChild
  return Boolean(first && first.isTextblock && first.content.size === 0)
}

function isComposingNow() {
  return Boolean(domComposing || editor?.view?.composing)
}

function emitComposingState(active) {
  const next = Boolean(active)
  if (next === lastEmittedComposing) return
  lastEmittedComposing = next
  post({ type: 'composing', active: next })
}

function flushPendingUpdatePost() {
  if (updateEmitTimer !== null) {
    clearTimeout(updateEmitTimer)
    updateEmitTimer = null
  }
  lastUpdatePostAt = Date.now()
  post({ type: 'update' })
}

function scheduleUpdatePost() {
  const now = Date.now()
  if (now - lastUpdatePostAt >= 140 && updateEmitTimer === null) {
    lastUpdatePostAt = now
    post({ type: 'update' })
    return
  }
  if (updateEmitTimer !== null) return
  const wait = Math.max(16, 140 - (now - lastUpdatePostAt))
  updateEmitTimer = setTimeout(() => {
    updateEmitTimer = null
    if (isComposingNow()) {
      pendingUpdateAfterComposition = true
      return
    }
    lastUpdatePostAt = Date.now()
    post({ type: 'update' })
  }, wait)
}

function postStateIfChanged({ force = false } = {}) {
  const st = state()
  const serialized = JSON.stringify(st)
  if (!force && serialized === lastPostedStateJson) return false
  lastPostedStateJson = serialized
  if (window.RecordingBridge && window.RecordingBridge.postMessage) {
    window.RecordingBridge.postMessage(serialized)
  }
  return true
}

const DEFAULT_DOC_FONT = '-apple-system, BlinkMacSystemFont, "Segoe UI", "Microsoft YaHei UI", "Noto Sans CJK SC", sans-serif'

function resolveFontStack(fontFamily) {
  const raw = String(fontFamily || '').trim()
  if (!raw) return ''
  const parts = raw
    .split(',')
    .map(p => p.trim().replace(/^['"]|['"]$/g, ''))
    .filter(Boolean)
  if (!parts.length) return ''
  const lower = parts.join(' ').toLowerCase()
  let fallback
  if (/consolas|courier|mono|menlo|fira code/.test(lower)) {
    fallback = ['"Cascadia Mono"', 'Consolas', '"Courier New"', 'monospace']
  } else if (/楷|kaiti|kai|wenkai|行楷/.test(lower)) {
    fallback = ['"KaiTi"', '"STKaiti"', '"Kaiti SC"', '"LXGW WenKai"', '"Noto Serif CJK SC"', 'serif']
  } else if (/仿宋|fangsong/.test(lower)) {
    fallback = ['"FangSong"', '"STFangsong"', '"Songti SC"', '"Noto Serif CJK SC"', 'serif']
  } else if (/宋|simsun|song|ming|times|georgia|cambria|serif/.test(lower)) {
    fallback = ['"SimSun"', '"STSong"', '"Songti SC"', '"Noto Serif CJK SC"', '"Source Han Serif SC"', 'Georgia', 'serif']
  } else {
    fallback = ['"Microsoft YaHei UI"', '"Microsoft YaHei"', '"MiSans"', '"PingFang SC"', '"Noto Sans CJK SC"', 'sans-serif']
  }
  const out = parts.map(p => `"${p}"`)
  const seen = new Set(parts.map(p => p.toLowerCase()))
  for (const fb of fallback) {
    const clean = fb.replace(/"/g, '').toLowerCase()
    if (!seen.has(clean)) {
      seen.add(clean)
      out.push(fb)
    }
  }
  return out.join(', ')
}

function surfaceContrastOf(hex) {
  if (!hex) return null
  const clean = String(hex).trim().replace(/^#/, '')
  if (!/^[0-9a-fA-F]{6}$/.test(clean)) return null
  const r = parseInt(clean.slice(0, 2), 16)
  const g = parseInt(clean.slice(2, 4), 16)
  const b = parseInt(clean.slice(4, 6), 16)
  const luma = 0.299 * r + 0.587 * g + 0.114 * b
  if (luma >= 165) return 'light'
  if (luma <= 115) return 'dark'
  return null
}

const RichBlockStyle = Extension.create({
  name: 'richBlockStyle',
  addGlobalAttributes() {
    return [
      {
        types: ['paragraph', 'heading'],
        attributes: {
          textAlign: {
            default: null,
            parseHTML: el => el.getAttribute('data-align') || el.style?.textAlign || null,
            renderHTML: attrs => {
              if (!attrs.textAlign || !['left', 'center', 'right', 'justify'].includes(attrs.textAlign)) return {}
              return { 'data-align': attrs.textAlign, style: `text-align:${attrs.textAlign}` }
            },
          },
          pbg: {
            default: null,
            parseHTML: el => el.getAttribute('data-docx-pbg') || null,
            renderHTML: attrs => {
              if (!attrs.pbg) return {}
              const out = {
                'data-docx-pbg': attrs.pbg,
                style: `background-color:${attrs.pbg};padding:8px 12px;border-radius:8px`,
              }
              const surface = surfaceContrastOf(attrs.pbg)
              if (surface) out['data-docx-surface'] = surface
              return out
            },
          },
          pborder: {
            default: null,
            parseHTML: el => el.getAttribute('data-docx-pborder') || null,
            renderHTML: attrs => {
              if (!attrs.pborder) return {}
              if (attrs.pleft) {
                return {
                  'data-docx-pborder': attrs.pborder,
                  'data-docx-pleft': 'true',
                  style: attrs.pbg
                    ? `border-left:3.5px solid ${attrs.pborder}`
                    : `border-left:3.5px solid ${attrs.pborder};padding:4px 0 4px 12px`,
                }
              }
              return {
                'data-docx-pborder': attrs.pborder,
                style: attrs.pbg
                  ? `border:1px solid ${attrs.pborder}`
                  : `border:1px solid ${attrs.pborder};padding:8px 12px;border-radius:8px`,
              }
            },
          },
          pleft: {
            default: false,
            parseHTML: el => el.getAttribute('data-docx-pleft') === 'true',
            renderHTML: () => ({}),
          },
          sb: {
            default: null,
            parseHTML: el => el.getAttribute('data-docx-sb') || null,
            renderHTML: attrs => attrs.sb ? { 'data-docx-sb': String(attrs.sb), style: `margin-top:${attrs.sb}pt` } : {},
          },
          sa: {
            default: null,
            parseHTML: el => el.getAttribute('data-docx-sa') || null,
            renderHTML: attrs => (attrs.sa !== null && attrs.sa !== undefined && attrs.sa !== '')
              ? { 'data-docx-sa': String(attrs.sa), style: `margin-bottom:${attrs.sa}pt` }
              : {},
          },
          indent: {
            default: null,
            parseHTML: el => el.getAttribute('data-docx-indent') || null,
            renderHTML: attrs => attrs.indent ? { 'data-docx-indent': String(attrs.indent), style: `text-indent:${attrs.indent}em` } : {},
          },
          docxStyle: {
            default: null,
            parseHTML: el => el.getAttribute('data-docx-style') || null,
            renderHTML: attrs => attrs.docxStyle ? { 'data-docx-style': String(attrs.docxStyle) } : {},
          },
        },
      },
    ]
  },
})

const RecordingStyle = Mark.create({
  name: 'recordingStyle',
  inclusive: false,
  addAttributes() {
    return {
      color: {
        default: null,
        parseHTML: element => element.getAttribute('data-recording-color'),
        renderHTML: attributes => attributes.color ? { 'data-recording-color': attributes.color } : {},
      },
      highlight: {
        default: null,
        parseHTML: element => element.getAttribute('data-recording-highlight'),
        renderHTML: attributes => attributes.highlight ? { 'data-recording-highlight': attributes.highlight } : {},
      },
      comment: {
        default: null,
        parseHTML: element => serializeCommentIds(parseCommentIds(element.getAttribute('data-recording-comment'))),
        renderHTML: attributes => {
          const ids = parseCommentIds(attributes.comment)
          if (!ids.length) return {}
          const out = { 'data-recording-comment': ids.join(',') }
          if (ids.length > 1) out['data-comment-depth'] = String(ids.length)
          return out
        },
      },
    }
  },
  parseHTML() { return [{ tag: 'span[data-recording-color]' }, { tag: 'span[data-recording-highlight]' }, { tag: 'span[data-recording-comment]' }] },
  renderHTML({ HTMLAttributes }) { return ['span', mergeAttributes(HTMLAttributes), 0] },
})

const TextFormat = Mark.create({
  name: 'textFormat',
  inclusive: true,
  addAttributes() {
    return {
      fontFamily: {
        default: null,
        parseHTML: el => el.getAttribute('data-recording-font') || null,
        renderHTML: () => ({}),
      },
      fontSize: {
        default: null,
        parseHTML: el =>
          el.getAttribute('data-recording-size') ||
          el.getAttribute('data-docx-size') ||
          null,
        renderHTML: () => ({}),
      },
      textColor: {
        default: null,
        parseHTML: el => el.getAttribute('data-docx-color') || null,
        renderHTML: () => ({}),
      },
      bgColor: {
        default: null,
        parseHTML: el => el.getAttribute('data-docx-bg') || null,
        renderHTML: () => ({}),
      },
    }
  },
  parseHTML() {
    return [
      { tag: 'span[data-recording-font]' },
      { tag: 'span[data-recording-size]' },
      { tag: 'span[data-docx-size]' },
      { tag: 'span[data-docx-color]' },
      { tag: 'span[data-docx-bg]' },
    ]
  },
  renderHTML({ mark }) {
    const a = mark.attrs || {}
    const attrs = {}
    const styles = []
    if (a.fontFamily) {
      attrs['data-recording-font'] = a.fontFamily
      const stack = resolveFontStack(a.fontFamily)
      if (stack) styles.push(`font-family:${stack}`)
    }
    if (a.fontSize) {
      attrs['data-recording-size'] = String(a.fontSize)
      attrs['data-docx-size'] = String(a.fontSize)
      styles.push(`font-size:${a.fontSize}pt`)
    }
    if (a.textColor) {
      attrs['data-docx-color'] = a.textColor
      styles.push(`color:${a.textColor}`)
    }
    if (a.bgColor) {
      attrs['data-docx-bg'] = a.bgColor
      styles.push(`background-color:${a.bgColor}`)
      const surface = surfaceContrastOf(a.bgColor)
      if (surface && !a.textColor) attrs['data-docx-surface'] = surface
    }
    if (styles.length) attrs.style = styles.join(';')
    return ['span', attrs, 0]
  },
})

function cellExtraAttrs() {
  return {
    bgColor: {
      default: null,
      parseHTML: el => el.getAttribute('data-docx-bg') || null,
      renderHTML: () => ({}),
    },
    borderColor: {
      default: null,
      parseHTML: el => el.getAttribute('data-docx-border') || null,
      renderHTML: () => ({}),
    },
    textAlign: {
      default: null,
      parseHTML: el => el.getAttribute('data-align') || null,
      renderHTML: () => ({}),
    },
  }
}

function buildCellHtmlAttrs(node) {
  const a = node.attrs || {}
  const attrs = {}
  const styles = []
  if (a.bgColor) {
    attrs['data-docx-bg'] = a.bgColor
    styles.push(`background-color:${a.bgColor}`)
    const surface = surfaceContrastOf(a.bgColor)
    if (surface) attrs['data-docx-surface'] = surface
  }
  if (a.borderColor) {
    attrs['data-docx-border'] = a.borderColor
    styles.push(`border-color:${a.borderColor}`)
  }
  if (a.textAlign && ['left', 'center', 'right', 'justify'].includes(a.textAlign)) {
    attrs['data-align'] = a.textAlign
    styles.push(`text-align:${a.textAlign}`)
  }
  if (styles.length) attrs.style = styles.join(';')
  return attrs
}

const TABLE_STYLES = ['modern', 'minimal', 'academic', 'striped', 'tinted']

const RichTable = Table.extend({
  addAttributes() {
    return {
      ...this.parent?.(),
      tableStyle: {
        default: null,
        parseHTML: el => {
          const raw = (el.getAttribute('data-table-style') || '').trim().toLowerCase()
          return TABLE_STYLES.includes(raw) && raw !== 'modern' ? raw : null
        },
        renderHTML: attrs => {
          const raw = (attrs.tableStyle || '').trim().toLowerCase()
          return TABLE_STYLES.includes(raw) && raw !== 'modern'
            ? { 'data-table-style': raw }
            : {}
        },
      },
      borderless: {
        default: false,
        parseHTML: el => el.getAttribute('data-docx-borderless') === 'true',
        renderHTML: attrs => attrs.borderless ? { 'data-docx-borderless': 'true' } : {},
      },
      tborder: {
        default: null,
        parseHTML: el => el.getAttribute('data-docx-tborder') || null,
        renderHTML: attrs => attrs.tborder ? { 'data-docx-tborder': attrs.tborder } : {},
      },
      colWidths: {
        default: null,
        parseHTML: el => el.getAttribute('data-docx-colwidths') || null,
        renderHTML: attrs => attrs.colWidths ? { 'data-docx-colwidths': attrs.colWidths } : {},
      },
    }
  },
})

const RichTableCell = TableCell.extend({
  addAttributes() {
    return {
      ...this.parent?.(),
      ...cellExtraAttrs(),
    }
  },
  renderHTML({ node, HTMLAttributes }) {
    return ['td', mergeAttributes(this.options.HTMLAttributes, HTMLAttributes, buildCellHtmlAttrs(node)), 0]
  },
})

const RichTableHeader = TableHeader.extend({
  addAttributes() {
    return {
      ...this.parent?.(),
      ...cellExtraAttrs(),
    }
  },
  renderHTML({ node, HTMLAttributes }) {
    return ['th', mergeAttributes(this.options.HTMLAttributes, HTMLAttributes, buildCellHtmlAttrs(node)), 0]
  },
})

const VaultImage = Image.extend({
  addNodeView() { return props => imageNodeView(props, post) },
  addAttributes() {
    return {
      ...this.parent?.(),
      displayWidth: {
        default: null,
        parseHTML: element => Number(element.getAttribute('data-recording-width')) || null,
        renderHTML: attributes => attributes.displayWidth ? {'data-recording-width': attributes.displayWidth} : {},
      },
      vaultSrc: {
        default: null,
        parseHTML: (element) => element.getAttribute('data-vault-src'),
        renderHTML: (attributes) => (attributes.vaultSrc ? { 'data-vault-src': attributes.vaultSrc } : {}),
      },
    }
  },
})

const VIDEO_EXT_RE = /\.(mp4|webm|mov|m4v|mkv|avi|ogv)$/i
const MAX_INLINE_PASTE_VIDEO_BYTES = 25 * 1024 * 1024

function isVideoFileCandidate(file, mimeType = '') {
  const mime = String(mimeType || file?.type || '').toLowerCase()
  if (mime.startsWith('video/')) return true
  const name = String(file?.name || '').trim()
  return Boolean(name && VIDEO_EXT_RE.test(name))
}

function forwardVideoFileToHost(file, mimeType = '') {
  if (!file) return false
  const name = String(file.name || '')
  const mime = String(mimeType || file.type || '')
  const size = typeof file.size === 'number' ? file.size : 0
  if (size > MAX_INLINE_PASTE_VIDEO_BYTES || typeof FileReader !== 'function') {
    post({ type: 'paste-clipboard-files', preferVideo: true, name, mime, size })
    return true
  }
  const reader = new FileReader()
  reader.onload = () => {
    post({ type: 'paste-video', mime, name, size, dataUrl: reader.result })
  }
  reader.onerror = () => {
    post({ type: 'paste-clipboard-files', preferVideo: true, name, mime, size })
  }
  reader.readAsDataURL(file)
  return true
}

const VaultVideo = Node.create({
  name: 'video',
  group: 'block',
  atom: true,
  draggable: true,
  selectable: true,
  addAttributes() {
    return {
      src: {
        default: null,
        parseHTML: (element) => element.getAttribute('src'),
        renderHTML: (attributes) => (attributes.src ? { src: attributes.src } : {}),
      },
      vaultSrc: {
        default: null,
        parseHTML: (element) => element.getAttribute('data-vault-src'),
        renderHTML: (attributes) => (attributes.vaultSrc ? { 'data-vault-src': attributes.vaultSrc } : {}),
      },
      title: {
        default: '',
        parseHTML: (element) =>
          element.getAttribute('data-title') || element.getAttribute('title') || '',
        renderHTML: (attributes) => (attributes.title ? { 'data-title': attributes.title } : {}),
      },
      displayWidth: {
        default: null,
        parseHTML: (element) => Number(element.getAttribute('data-recording-width')) || null,
        renderHTML: (attributes) =>
          attributes.displayWidth ? { 'data-recording-width': attributes.displayWidth } : {},
      },
    }
  },
  parseHTML() {
    return [{ tag: 'video[data-vault-src]' }, { tag: 'video[src]' }]
  },
  renderHTML({ HTMLAttributes }) {
    return [
      'video',
      mergeAttributes(
        { controls: 'controls', playsinline: 'playsinline', preload: 'metadata' },
        HTMLAttributes,
      ),
    ]
  },
  addNodeView() {
    return (props) => videoNodeView(props, post)
  },
})

function post(message) {
  const payload = JSON.stringify(message)
  if (window.RecordingBridge && window.RecordingBridge.postMessage) {
    window.RecordingBridge.postMessage(payload)
  }
}

function protectAdjacentImage(backward, event) {
  if (!editor.state.selection.empty) return false
  const { $from } = editor.state.selection
  if ($from.depth !== 1 || (backward ? $from.parentOffset !== 0 : $from.parentOffset !== $from.parent.content.size)) return false
  const boundary = backward ? $from.before(1) : $from.after(1)
  const resolved = editor.state.doc.resolve(boundary)
  const adjacent = backward ? resolved.nodeBefore : resolved.nodeAfter
  if (adjacent?.type.name !== 'image' && adjacent?.type.name !== 'video') return false
  event.preventDefault()
  editor.commands.setNodeSelection(backward ? boundary - adjacent.nodeSize : boundary)
  return true
}

function isEditorUnfocused() {
  return editorBlurred || !editor.view.hasFocus()
}

function resolveBookmarkSelection(entry) {
  if (!entry) return null
  try {
    const selection = entry.bookmark.resolve(editor.state.doc)
    if (!selection.empty && editor.state.doc.textBetween(selection.from, selection.to, '\n') === entry.text) {
      return selection
    }
  } catch {}
  return null
}

function cachedFormatSelection() {
  const resolved = resolveBookmarkSelection(lastFormatSelection)
  if (resolved) return resolved
  lastFormatSelection = null
  return null
}

function cachedCaretSelection() {
  if (!lastCaretBookmark) return null
  try {
    return lastCaretBookmark.resolve(editor.state.doc)
  } catch {}
  lastCaretBookmark = null
  return null
}

function rememberFormatSelection({ fromBlur = false } = {}) {
  const selection = editor.state.selection
  if (!selection.empty) {
    const text = editor.state.doc.textBetween(selection.from, selection.to, '\n')
    if (text.length > 0) {
      lastFormatSelection = {
        bookmark: selection.getBookmark(),
        text,
      }
      lastCaretBookmark = selection.getBookmark()
    }
  } else if (!fromBlur && !editorBlurred) {
    lastCaretBookmark = selection.getBookmark()
  }
}

function resolveActiveOrCachedSelection() {
  const live = editor.state.selection
  if (!live.empty && !isEditorUnfocused()) return live
  const cached = cachedFormatSelection()
  if (cached) return cached
  if (isEditorUnfocused()) {
    const caret = cachedCaretSelection()
    if (caret) return caret
  }
  return live
}

function hasAncestor(selection, typeName, attrs) {
  const { $from } = selection
  for (let d = $from.depth; d > 0; d--) {
    const node = $from.node(d)
    if (node.type.name === typeName) {
      if (!attrs) return true
      if (Object.entries(attrs).every(([k, v]) => node.attrs[k] === v)) return true
    }
  }
  return false
}

function ancestorAttr(selection, typeNames, attrName) {
  const { $from } = selection
  for (let d = $from.depth; d > 0; d--) {
    const node = $from.node(d)
    if (typeNames.includes(node.type.name)) {
      return node.attrs?.[attrName] || null
    }
  }
  return null
}

function hasMarkInSelection(selection, markName) {
  if (selection === editor.state.selection) return editor.isActive(markName)
  const markType = editor.schema.marks[markName]
  if (!markType) return false
  if (selection.empty) return Boolean(markType.isInSet(selection.$from.marks()))
  return editor.state.doc.rangeHasMark(selection.from, selection.to, markType)
}

function markAttrInSelection(selection, markName, attrName) {
  if (selection === editor.state.selection) {
    const stored = editor.state.storedMarks
    if (selection.empty && stored) {
      const m = stored.find(item => item.type.name === markName)
      if (m) return m.attrs?.[attrName] || null
    }
    return editor.getAttributes(markName)[attrName] || null
  }
  const markType = editor.schema.marks[markName]
  if (!markType) return null
  if (selection.empty) {
    const found = selection.$from.marks().find(m => m.type === markType)
    return found?.attrs?.[attrName] || null
  }
  let value = null
  editor.state.doc.nodesBetween(selection.from, selection.to, node => {
    if (!node.isText || value !== null) return
    const found = node.marks.find(m => m.type === markType && m.attrs[attrName])
    if (found) value = found.attrs[attrName]
  })
  return value
}

function styleAttrInSelection(selection, attrName) {
  return markAttrInSelection(selection, 'recordingStyle', attrName)
}

function computeCommentAnchors() {
  const anchors = {}, lastParents = {}
  editor.state.doc.descendants((node, _pos, parent) => {
    if (!node.isText) return
    for (const mark of node.marks) {
      if (mark.type.name !== 'recordingStyle' || !mark.attrs.comment) continue
      const ids = parseCommentIds(mark.attrs.comment)
      for (const id of ids) {
        if (lastParents[id] && lastParents[id] !== parent) anchors[id] += '\n'
        anchors[id] = (anchors[id] || '') + node.text
        lastParents[id] = parent
      }
    }
  })
  return anchors
}

function inspectCommentSelection(selection) {
  if (!selection || selection.empty) {
    return { status: 'empty', id: null, ids: [], exactIds: [], text: '' }
  }
  const text = editor.state.doc.textBetween(selection.from, selection.to, '\n')
  if (!text.trim()) {
    return { status: 'empty', id: null, ids: [], exactIds: [], text: '' }
  }
  const allIds = []
  const seenAll = new Set()
  let commonIds = null
  let hasText = false
  editor.state.doc.nodesBetween(selection.from, selection.to, node => {
    if (!node.isText || !node.text || !node.text.trim()) return
    hasText = true
    const mark = node.marks?.find(m => m.type.name === 'recordingStyle' && m.attrs.comment)
    const ids = mark ? parseCommentIds(mark.attrs.comment) : []
    for (const id of ids) {
      if (!seenAll.has(id)) {
        seenAll.add(id)
        allIds.push(id)
      }
    }
    const idSet = new Set(ids)
    if (commonIds === null) {
      commonIds = idSet
    } else {
      for (const existing of Array.from(commonIds)) {
        if (!idSet.has(existing)) commonIds.delete(existing)
      }
    }
  })
  if (!hasText || allIds.length === 0) {
    return { status: 'ok', id: null, ids: [], exactIds: [], text }
  }
  const exactIds = []
  if (commonIds && commonIds.size > 0) {
    const anchors = computeCommentAnchors()
    for (const id of allIds) {
      if (commonIds.has(id) && anchors[id] === text) {
        exactIds.push(id)
      }
    }
  }
  if (exactIds.length > 0) {
    return { status: 'existing', id: exactIds[0], ids: allIds, exactIds, text }
  }
  return { status: 'overlap', id: allIds[0], ids: allIds, exactIds: [], text }
}

function isZhLocale() {
  return String(document?.documentElement?.lang || '').toLowerCase().startsWith('zh')
}

function isCoarsePointer() {
  try {
    return typeof window.matchMedia === 'function' && window.matchMedia('(pointer: coarse)').matches
  } catch {
    return false
  }
}

function isTouchOrMobileContext(event) {
  if (!contextMenuEnabled) return true
  if (isCoarsePointer()) return true
  if (event?.pointerType && event.pointerType !== 'mouse') return true
  try {
    const ua = String(navigator?.userAgent || '')
    if (/Android|iPhone|iPad|iPod|Mobile/i.test(ua)) return true
  } catch {}
  return false
}

function hideSelectionBubble() {
  if (bubbleRaf !== null && typeof window.cancelAnimationFrame === 'function') {
    window.cancelAnimationFrame(bubbleRaf)
    bubbleRaf = null
  }
  if (!bubbleVisible && activeBubbleCommentId === null && activeBubbleCommentIds.length === 0) {
    return
  }
  bubbleVisible = false
  activeBubbleCommentId = null
  activeBubbleCommentIds = []
  const el = document?.getElementById?.('recording-selection-bubble')
  if (el) el.hidden = true
}

function hideCommentTooltip() {
  if (tooltipTimer !== null) {
    clearTimeout(tooltipTimer)
    tooltipTimer = null
  }
  if (activeTooltipId === null) return
  activeTooltipId = null
  const el = document?.getElementById?.('recording-comment-tooltip')
  if (el) el.hidden = true
}

function isEventInsideContextMenu(event) {
  const menuEl = document?.getElementById?.('recording-context-menu')
  const target = event?.target
  if (!menuEl || !target || typeof target.nodeType !== 'number') return false
  try {
    return menuEl.contains(target)
  } catch {
    return false
  }
}

function hasLiveDomSelectionInEditor() {
  try {
    const domSel = window.getSelection?.()
    if (!domSel || domSel.rangeCount === 0 || domSel.isCollapsed) return null
    const text = String(domSel.toString() || '')
    if (!text.trim()) return null
    const editorDom = editor?.view?.dom
    if (editorDom) {
      const range = domSel.getRangeAt(0)
      const anchorIn = domSel.anchorNode && editorDom.contains(domSel.anchorNode)
      const focusIn = domSel.focusNode && editorDom.contains(domSel.focusNode)
      const startIn = range?.startContainer && editorDom.contains(range.startContainer)
      const endIn = range?.endContainer && editorDom.contains(range.endContainer)
      if (!anchorIn && !focusIn && !startIn && !endIn) return null
      return { domSel, range, text }
    }
    return { domSel, range: domSel.getRangeAt(0), text }
  } catch {
    return null
  }
}

function syncProseMirrorSelectionFromDom(domInfo) {
  if (!domInfo?.range || !editor?.view?.posAtDOM) return null
  try {
    const { range } = domInfo
    const rawStart = editor.view.posAtDOM(range.startContainer, range.startOffset)
    const rawEnd = editor.view.posAtDOM(range.endContainer, range.endOffset)
    if (typeof rawStart !== 'number' || typeof rawEnd !== 'number') return null
    const docSize = editor.state.doc.content.size
    const from = Math.max(0, Math.min(docSize, Math.min(rawStart, rawEnd)))
    const to = Math.max(0, Math.min(docSize, Math.max(rawStart, rawEnd)))
    if (to <= from) return null
    const text = editor.state.doc.textBetween(from, to, '\n')
    if (!text.trim()) return null
    const cur = editor.state.selection
    if (cur && !cur.empty && cur.from === from && cur.to === to) return cur
    const nextSel = TextSelection.create(editor.state.doc, from, to)
    editor.view.dispatch(editor.state.tr.setSelection(nextSel).setMeta('addToHistory', false))
    return editor.state.selection
  } catch {
    return null
  }
}

function resolveTouchSelection() {
  const pmSel = editor?.state?.selection
  const domInfo = hasLiveDomSelectionInEditor()
  if (domInfo) {
    const pmText = pmSel && !pmSel.empty
      ? editor.state.doc.textBetween(pmSel.from, pmSel.to, '\n')
      : ''
    if (!pmSel || pmSel.empty || pmText.trim() !== domInfo.text.trim()) {
      const synced = syncProseMirrorSelectionFromDom(domInfo)
      if (synced && !synced.empty) return synced
    }
  }
  if (pmSel && !pmSel.empty) {
    const text = editor.state.doc.textBetween(pmSel.from, pmSel.to, '\n')
    if (text.trim()) return pmSel
  }
  return null
}

function selectionViewportRect(selection) {
  try {
    const domSel = window.getSelection?.()
    if (domSel && domSel.rangeCount > 0 && !domSel.isCollapsed) {
      const range = domSel.getRangeAt(0)
      const rect = range.getBoundingClientRect()
      if (rect && (rect.width > 0 || rect.height > 0)) return rect
      const rects = range.getClientRects?.()
      if (rects && rects.length > 0) {
        let top = Infinity
        let left = Infinity
        let bottom = -Infinity
        let right = -Infinity
        for (const r of rects) {
          if (!r || (r.width <= 0 && r.height <= 0)) continue
          if (r.top < top) top = r.top
          if (r.left < left) left = r.left
          if (r.bottom > bottom) bottom = r.bottom
          if (r.right > right) right = r.right
        }
        if (Number.isFinite(top) && Number.isFinite(bottom)) {
          return {
            top,
            bottom,
            left,
            right,
            width: Math.max(1, right - left),
            height: Math.max(1, bottom - top),
          }
        }
      }
    }
  } catch {}
  try {
    if (selection && !selection.empty && editor?.view?.coordsAtPos) {
      const start = editor.view.coordsAtPos(selection.from)
      const end = editor.view.coordsAtPos(selection.to)
      const top = Math.min(start.top, end.top)
      const bottom = Math.max(start.bottom, end.bottom)
      const left = Math.min(start.left, end.left)
      const right = Math.max(start.right, end.right)
      if (right > left || bottom > top) {
        return { top, bottom, left, right, width: Math.max(1, right - left), height: Math.max(1, bottom - top) }
      }
    }
  } catch {}
  return null
}

function normalizeContextChunk(raw) {
  return String(raw || '')
    .replace(/\r\n?/g, '\n')
    .replace(/[ \t\f\v]+/g, ' ')
    .replace(/ *\n */g, '\n')
    .replace(/\n{2,}/g, '\n')
}

function isWordJoinChar(ch) {
  return Boolean(ch && /[A-Za-z0-9_']/.test(ch))
}

function trimLeadingContext(raw, maxLen = 240) {
  let text = normalizeContextChunk(raw).replace(/^\s+/, '')
  if (text.length <= maxLen) return text
  let cut = text.length - maxLen
  if (cut > 0 && isWordJoinChar(text[cut - 1]) && isWordJoinChar(text[cut])) {
    while (cut < text.length && isWordJoinChar(text[cut])) cut++
  }
  return text.slice(cut).replace(/^\s+/, '')
}

function trimTrailingContext(raw, maxLen = 240) {
  let text = normalizeContextChunk(raw).replace(/\s+$/, '')
  if (text.length <= maxLen) return text
  let cut = maxLen
  if (cut < text.length && isWordJoinChar(text[cut - 1]) && isWordJoinChar(text[cut])) {
    while (cut > 0 && isWordJoinChar(text[cut - 1])) cut--
  }
  return text.slice(0, cut).replace(/\s+$/, '')
}

function extractSelectionContextDetails(selection, selectedText) {
  if (!selection || selection.empty) return { context: '', markedContext: '' }
  try {
    const doc = editor.state.doc
    const docSize = doc.content.size
    const beforeStart = Math.max(0, selection.from - 420)
    const afterEnd = Math.min(docSize, selection.to + 420)
    let rawBefore = doc.textBetween(beforeStart, selection.from, '\n', ' ')
    let rawSelected = doc.textBetween(selection.from, selection.to, '\n', ' ')
    let rawAfter = doc.textBetween(selection.to, afterEnd, '\n', ' ')

    // Keep <<<...>>> tightly wrapped around the trimmed selected text so
    // whitespace stays outside the marker.
    const leadWs = rawSelected.match(/^\s+/)
    if (leadWs) {
      rawBefore += leadWs[0]
      rawSelected = rawSelected.slice(leadWs[0].length)
    }
    const trailWs = rawSelected.match(/\s+$/)
    if (trailWs) {
      rawAfter = trailWs[0] + rawAfter
      rawSelected = rawSelected.slice(0, rawSelected.length - trailWs[0].length)
    }

    const coreSelected = normalizeContextChunk(rawSelected || selectedText || '').trim()
    if (!coreSelected) return { context: '', markedContext: '' }

    const before = trimLeadingContext(rawBefore, 240)
    const after = trimTrailingContext(rawAfter, 240)
    if (!before.trim() && !after.trim()) {
      return { context: '', markedContext: '' }
    }

    const markedContext = `${before}<<<${coreSelected}>>>${after}`.trim()
    const plainContext = `${before}${coreSelected}${after}`.replace(/\s+/g, ' ').trim()
    if (!plainContext || plainContext === coreSelected.replace(/\s+/g, ' ')) {
      return { context: '', markedContext: '' }
    }
    return { context: plainContext, markedContext }
  } catch {
    return { context: '', markedContext: '' }
  }
}

function extractSelectionContext(selection, selectedText) {
  return extractSelectionContextDetails(selection, selectedText).context
}

function cancelTouchSelectionMenu() {
  if (touchSelectionTimer !== null) {
    clearTimeout(touchSelectionTimer)
    touchSelectionTimer = null
  }
}

function updateSelectionBubble() {
  bubbleRaf = null
  // PN-BUG-032: Horizontal selection bubble is retired on both desktop and
  // mobile. Desktop uses right-click vertical menu; touch/mobile opens the same
  // vertical menu automatically once the selection settles.
  hideSelectionBubble()
}

function scheduleSelectionBubble() {
  hideSelectionBubble()
  if (isTouchOrMobileContext()) {
    scheduleTouchSelectionMenu()
  }
}

function scheduleTouchSelectionMenu(delayMs = 260, { hideCurrent = true } = {}) {
  cancelTouchSelectionMenu()
  if (!isTouchOrMobileContext()) return
  const domInfo = hasLiveDomSelectionInEditor()
  const selection = resolveTouchSelection()
  if (!selection) {
    hideContextMenu()
    contextMenuBookmark = null
    return
  }
  if (isEditorUnfocused() && !domInfo) {
    hideContextMenu()
    contextMenuBookmark = null
    return
  }
  // Hide while the user is actively dragging handles or resizing the selection.
  if (hideCurrent) {
    hideContextMenu()
  }
  // PN-BUG-038: Always schedule a debounced restore even when touchPointerActive
  // is true. On Android WebView, dragging native teardrop selection handles lets
  // Chromium's TouchSelectionController swallow touchend/touchcancel, which
  // previously left touchPointerActive stuck at true and suppressed the pill
  // permanently after expanding a selection across multiple characters.
  const effectiveDelay = touchPointerActive ? Math.max(delayMs, 300) : Math.max(0, delayMs)
  touchSelectionTimer = setTimeout(() => {
    touchSelectionTimer = null
    if (touchPointerActive) {
      const idleMs = Date.now() - lastTouchActivityAt
      if (idleMs < 240) {
        scheduleTouchSelectionMenu(220, { hideCurrent: false })
        return
      }
      touchPointerActive = false
      pointerSelecting = false
    }
    openTouchSelectionMenuNow()
  }, effectiveDelay)
}

function openTouchSelectionMenuNow() {
  cancelTouchSelectionMenu()
  if (!isTouchOrMobileContext() || touchPointerActive) {
    return false
  }
  const domInfo = hasLiveDomSelectionInEditor()
  const selection = resolveTouchSelection()
  if (!selection || selection.empty) {
    hideContextMenu()
    contextMenuBookmark = null
    return false
  }
  if (isEditorUnfocused()) {
    if (!domInfo) {
      hideContextMenu()
      contextMenuBookmark = null
      return false
    }
    // Native teardrop handles or IME panel switches on Android can transiently
    // flicker focus while keeping an active DOM selection inside the editor.
    setEditorBlurred(false)
  }
  const selText = editor.state.doc.textBetween(selection.from, selection.to, '\n')
  if (!selText.trim()) {
    hideContextMenu()
    contextMenuBookmark = null
    return false
  }
  const rect = selectionViewportRect(selection)
  if (!rect || (rect.width === 0 && rect.height === 0)) {
    hideContextMenu()
    return false
  }
  const effectiveVh = currentEffectiveViewportHeight()
  if (effectiveVh > 0 && (rect.bottom <= 0 || rect.top >= effectiveVh)) {
    hideContextMenu()
    return false
  }
  return openUnifiedSelectionMenu({
    selection,
    anchorRect: rect,
    showShortcuts: false,
    touchMode: true,
    layout: 'pill',
    target: null,
  })
}

function showCommentTooltip(targetEl, ids) {
  const tooltip = document?.getElementById?.('recording-comment-tooltip')
  const idList = Array.isArray(ids) ? ids : parseCommentIds(ids)
  if (!tooltip || !targetEl || !idList.length) return
  const entries = idList
    .map(id => ({ id, preview: String(commentPreviews[id] || '').trim() }))
    .filter(item => item.preview)
  if (!entries.length) return
  if (!editor.state.selection.empty || pointerSelecting) return
  const rect = targetEl.getBoundingClientRect?.()
  if (!rect || (rect.width === 0 && rect.height === 0)) return
  const zh = isZhLocale()
  const titleEl = document.getElementById('recording-comment-tooltip-title')
  const hintEl = document.getElementById('recording-comment-tooltip-hint')
  const bodyEl = document.getElementById('recording-comment-tooltip-body')
  if (titleEl) {
    titleEl.textContent = entries.length > 1
      ? (zh ? `批注 (${entries.length})` : `Annotations (${entries.length})`)
      : (zh ? '批注' : 'Annotation')
  }
  if (hintEl) hintEl.textContent = entries.length > 1 ? (zh ? '点击查看全部' : 'Click to view all') : (zh ? '点击查看' : 'Click to view')
  if (bodyEl) {
    bodyEl.textContent = entries.length === 1
      ? entries[0].preview
      : entries.map((item, idx) => `${idx + 1}. ${item.preview}`).join('\n')
  }
  tooltip.hidden = false
  activeTooltipId = idList.join(',')
  const tw = tooltip.offsetWidth || 240
  const th = tooltip.offsetHeight || 68
  const vw = window.innerWidth || document.documentElement?.clientWidth || 800
  const vh = window.innerHeight || document.documentElement?.clientHeight || 600
  const centerX = rect.left + rect.width / 2
  const left = Math.max(12, Math.min(vw - tw - 12, Math.round(centerX - tw / 2)))
  let top = Math.round(rect.top - th - 8)
  if (top < 8) {
    top = Math.min(vh - th - 8, Math.round(rect.bottom + 8))
  }
  tooltip.style.left = `${left}px`
  tooltip.style.top = `${Math.max(8, top)}px`
}

// Preserve CellSelection across the native toolbar focus change. A text
// formatting bookmark may still point to a range outside this table.
function tableSelection() {
  const live = editor.state.selection
  const cached = isEditorUnfocused() && cachedCaretSelection()
  return cached && hasAncestor(cached, 'table') ? cached : live
}

function changeTable(command) {
  const target = tableSelection()
  if (!hasAncestor(target, 'table')) return false
  lastFormatSelection = formatBookmark = null
  setEditorBlurred(false)
  const { state, view } = editor
  const selected = state.selection.eq(target) ? state : state.apply(state.tr.setSelection(target))
  const rect = selectedRect(selected)
  const row = command === addRowAfter ? rect.bottom : rect.top
  const col = command === addColumnAfter ? rect.right : rect.left
  if ((command === deleteRow && rect.bottom - rect.top === rect.map.height) ||
      (command === deleteColumn && rect.right - rect.left === rect.map.width)) {
    post({type: 'confirm-delete-table', at: rect.tableStart - 1})
    return false
  }
  return command(selected, tr => {
    const table = tr.doc.nodeAt(rect.tableStart - 1)
    const map = TableMap.get(table)
    const cell = map.map[Math.min(row, map.height - 1) * map.width + Math.min(col, map.width - 1)]
    tr.setSelection(Selection.near(tr.doc.resolve(rect.tableStart + cell + 1)))
    view.dispatch(closeHistory(tr).scrollIntoView())
    lastCaretBookmark = view.state.selection.getBookmark()
    view.focus()
  })
}

function tableStart(selection) {
  const { $from } = selection
  for (let depth = $from.depth; depth > 0; depth--) {
    if ($from.node(depth).type.name === 'table') return $from.before(depth)
  }
  return null
}

function beforeTable(at = tableStart(tableSelection())) {
  if (at == null) return false
  const { state, view } = editor
  const previous = state.doc.resolve(at).nodeBefore
  const tr = state.tr
  let pos = at - 1
  if (!previous?.isTextblock) {
    tr.insert(at, state.schema.nodes.paragraph.create())
    pos = at + 1
  }
  lastFormatSelection = formatBookmark = null
  setEditorBlurred(false)
  view.dispatch(tr.setSelection(TextSelection.create(tr.doc, pos)).scrollIntoView())
  lastCaretBookmark = view.state.selection.getBookmark()
  view.focus()
  return true
}

function removeBlankBeforeTable(event) {
  const { state, view } = editor
  if (!state.selection.empty) return false
  const { $from } = state.selection
  if ($from.depth === 1 && $from.parent.type.name === 'paragraph' &&
      !$from.parent.content.size && state.doc.nodeAt($from.after())?.type.name === 'table') {
    event.preventDefault()
    view.dispatch(state.tr.delete($from.before(), $from.after()).scrollIntoView())
    return true
  }
  const at = tableStart(state.selection)
  if (at == null || state.selection.from !== at + 4) return false
  const previous = state.doc.resolve(at).nodeBefore
  if (previous?.type.name !== 'paragraph' || previous.content.size) return false
  event.preventDefault()
  view.dispatch(state.tr.delete(at - previous.nodeSize, at).scrollIntoView())
  return true
}

function formatChain() {
  const bookmarked = resolveBookmarkSelection(formatBookmark)
  formatBookmark = null
  const target = bookmarked || resolveActiveOrCachedSelection()
  setEditorBlurred(false)
  const chain = editor.chain().focus()
  if (!target.empty || target.from !== editor.state.selection.from || target.to !== editor.state.selection.to) {
    chain.setTextSelection({ from: target.from, to: target.to })
  }
  return chain
}

function hasAnyTextFormat(attrs) {
  return Boolean(attrs && (attrs.fontFamily || attrs.fontSize || attrs.textColor || attrs.bgColor))
}

function applyTextFormat(attribute, value) {
  let selection = editor.state.selection
  if (formatBookmark) {
    try { selection = formatBookmark.bookmark.resolve(editor.state.doc) } catch { formatBookmark = null }
    if (formatBookmark && editor.state.doc.textBetween(selection.from, selection.to, '\n') !== formatBookmark.text) {
      formatBookmark = null
      selection = resolveActiveOrCachedSelection()
    }
  } else if (selection.empty || isEditorUnfocused()) {
    selection = resolveActiveOrCachedSelection()
  }
  formatBookmark = null
  setEditorBlurred(false)
  const type = editor.schema.marks.textFormat
  if (!type) return false

  if (selection.empty) {
    const baseMarks = editor.state.storedMarks || selection.$from.marks()
    const old = baseMarks.find(m => m.type === type)
    const attrs = { ...(old?.attrs || {}), [attribute]: value || null }
    let tr = editor.state.tr.setSelection(selection)
    tr = tr.removeStoredMark(type)
    if (hasAnyTextFormat(attrs)) {
      tr = tr.addStoredMark(type.create(attrs))
    }
    editor.view.dispatch(tr)
    editor.view.focus()
    rememberFormatSelection()
    post(state())
    return true
  }

  editor.view.dispatch(closeHistory(editor.state.tr))
  let tr = editor.state.tr.setSelection(selection)
  editor.state.doc.nodesBetween(selection.from, selection.to, (node, pos) => {
    if (!node.isText) return
    const old = node.marks.find(mark => mark.type === type)
    const attrs = { ...(old?.attrs || {}), [attribute]: value || null }
    const from = Math.max(pos, selection.from)
    const to = Math.min(pos + node.nodeSize, selection.to)
    tr = tr.removeMark(from, to, type)
    if (hasAnyTextFormat(attrs)) tr = tr.addMark(from, to, type.create(attrs))
  })
  editor.view.dispatch(tr)
  editor.view.dispatch(closeHistory(editor.state.tr))
  editor.view.focus()
  rememberFormatSelection()
  post(state())
  return true
}

function applySelectionStyle(attribute, value) {
  let selection = editor.state.selection
  if (formatBookmark) {
    try { selection = formatBookmark.bookmark.resolve(editor.state.doc) } catch { formatBookmark = null; return false }
    if (editor.state.doc.textBetween(selection.from, selection.to, '\n') !== formatBookmark.text) { formatBookmark = null; return false }
  } else if (selection.empty || isEditorUnfocused()) {
    const cached = cachedFormatSelection()
    if (cached) selection = cached
  }
  formatBookmark = null
  setEditorBlurred(false)
  if (selection.empty) return false
  const type = editor.schema.marks.recordingStyle
  const fmtType = editor.schema.marks.textFormat
  const clearFmtAttr = attribute === 'color' ? 'textColor' : attribute === 'highlight' ? 'bgColor' : null
  editor.view.dispatch(closeHistory(editor.state.tr))
  let tr = editor.state.tr.setSelection(selection)
  editor.state.doc.nodesBetween(selection.from, selection.to, (node, pos) => {
    if (!node.isText) return
    const old = node.marks.find(mark => mark.type === type)
    const attrs = {...old?.attrs, [attribute]:value}
    const from = Math.max(pos, selection.from), to = Math.min(pos + node.nodeSize, selection.to)
    tr = tr.removeMark(from, to, type)
    if (attrs.color || attrs.highlight || attrs.comment) tr = tr.addMark(from, to, type.create(attrs))
    // Clear overriding DOCX inline color/bg when user explicitly changes or clears text color/highlight
    if (clearFmtAttr && fmtType) {
      const oldFmt = node.marks.find(mark => mark.type === fmtType)
      if (oldFmt && oldFmt.attrs?.[clearFmtAttr]) {
        const nextFmt = { ...oldFmt.attrs, [clearFmtAttr]: null }
        tr = tr.removeMark(from, to, fmtType)
        if (hasAnyTextFormat(nextFmt)) tr = tr.addMark(from, to, fmtType.create(nextFmt))
      }
    }
  })
  editor.view.dispatch(tr)
  editor.view.dispatch(closeHistory(editor.state.tr))
  editor.view.focus()
  rememberFormatSelection()
  post(state())
  return true
}

function state() {
  const target = resolveActiveOrCachedSelection()
  const commentInfo = inspectCommentSelection(target)
  return {
    type: 'state',
    bold: hasMarkInSelection(target, 'bold'),
    italic: hasMarkInSelection(target, 'italic'),
    underline: hasMarkInSelection(target, 'underline'),
    strike: hasMarkInSelection(target, 'strike'),
    heading: hasAncestor(target, 'heading', { level: 1 }) ? 1 : hasAncestor(target, 'heading', { level: 2 }) ? 2 : hasAncestor(target, 'heading', { level: 3 }) ? 3 : 0,
    bullet: hasAncestor(target, 'bulletList'),
    ordered: hasAncestor(target, 'orderedList'),
    task: hasAncestor(target, 'taskList'),
    quote: hasAncestor(target, 'blockquote'),
    inTable: hasAncestor(tableSelection(), 'table'),
    tableStyle: ancestorAttr(tableSelection(), ['table'], 'tableStyle') || 'modern',
    color: styleAttrInSelection(target, 'color') || markAttrInSelection(target, 'textFormat', 'textColor'),
    highlight: styleAttrInSelection(target, 'highlight') || markAttrInSelection(target, 'textFormat', 'bgColor'),
    font: markAttrInSelection(target, 'textFormat', 'fontFamily'),
    fontSize: markAttrInSelection(target, 'textFormat', 'fontSize'),
    align: ancestorAttr(target, ['paragraph', 'heading'], 'textAlign'),
    commentId: styleAttrInSelection(target, 'comment'),
    commentIds: commentInfo.ids,
    commentExactIds: commentInfo.exactIds,
    commentStatus: commentInfo.status,
    canUndo: editor.can().undo(),
    canRedo: editor.can().redo(),
    // Windows WebView2 HWND / Android PlatformView can blur or collapse the
    // native range when clicking Flutter's floating formatting island. Keep
    // tools, active marks/blocks and bookmark alive until user moves caret.
    selection: !target.empty ? editor.state.doc.textBetween(target.from, target.to, '\n') : '',
  }
}

let miniMapTarget = null

function editMiniMap(pos, node) {
  if (miniMapTarget) return
  const { $from } = tableSelection()
  // Block attachments must sit outside lists, quotes and table cells.
  miniMapTarget = node ? {pos, node} :
    {pos: $from.depth > 1 || $from.parent.type.name === 'codeBlock'
      ? $from.after(1) : $from.pos}
  post({type: 'edit-mini-map', outline: node?.attrs.outline || ''})
}

function finishMiniMap(outline) {
  const target = miniMapTarget
  miniMapTarget = null
  if (!target || !outline || !readOutline(outline)) return false
  const { pos, node } = target
  if (node && !editor.state.doc.nodeAt(pos)?.eq(node)) return false
  const at = node ? {from: pos, to: pos + node.nodeSize} : pos
  const content = {type: 'miniMap', attrs: {outline}}
  setEditorBlurred(false)
  editor.view.dispatch(closeHistory(editor.state.tr))
  const inserted = editor.chain().insertContentAt(at, content).focus().run()
  editor.view.dispatch(closeHistory(editor.state.tr))
  return inserted
}

const editor = new Editor({
  element: document.querySelector('#editor'),
  extensions: [
    StarterKit.configure({
      heading: { levels: [1, 2, 3] },
      link: { openOnClick: false, autolink: true },
    }),
    miniMapExtension(editMiniMap, isZhLocale),
    RichBlockStyle,
    VaultImage.configure({ allowBase64: true }),
    VaultVideo,
    RecordingStyle,
    TextFormat,
    TaskList,
    TaskItem.extend({ content: 'paragraph block*' }).configure({ nested: true }),
    RichTable.configure({ resizable: false }),
    TableRow,
    RichTableHeader,
    RichTableCell,
    Placeholder.configure({
      placeholder: () => document.documentElement.lang === 'zh-CN' ? '开始记录' : 'Start writing',
    }),
  ],
  editorProps: {
    attributes: { spellcheck: 'false' },
    handleClick(_view, _pos, event) {
      const image = event.target?.closest?.('img[data-vault-src]')
      if (image) {
        const src = image.getAttribute('data-vault-src')
        let at = null
        editor.state.doc.descendants((node, pos) => {
          if (node.type.name === 'image' && node.attrs.vaultSrc === src && editor.view.nodeDOM(pos) === image) at = pos
        })
        if (at !== null) post({type: 'image-open', src, at})
        return true
      }
      const rawComment = event.target?.closest?.('[data-recording-comment]')?.getAttribute('data-recording-comment')
      const commentIds = parseCommentIds(rawComment)
      if (commentIds.length && editor.state.selection.empty) {
        post({ type: 'comment-open', id: commentIds[0], ids: commentIds })
      }
      return false
    },
    handlePaste(_view, event) {
      const items = event.clipboardData?.items
      if (items) {
        for (const item of items) {
          if (item.type && item.type.startsWith('image/')) {
            const file = item.getAsFile?.()
            if (!file) continue
            const reader = new FileReader()
            reader.onload = () => post({ type: 'paste-image', mime: item.type, dataUrl: reader.result })
            reader.readAsDataURL(file)
            return true
          }
          if (item.kind === 'file' || (item.type && item.type.startsWith('video/'))) {
            const file = item.getAsFile?.()
            if (file && isVideoFileCandidate(file, item.type)) {
              event.preventDefault()
              return forwardVideoFileToHost(file, item.type)
            }
          }
        }
      }
      const clipFiles = event.clipboardData?.files
      if (clipFiles && clipFiles.length > 0) {
        for (const file of clipFiles) {
          if (isVideoFileCandidate(file, file.type)) {
            event.preventDefault()
            return forwardVideoFileToHost(file, file.type)
          }
        }
      }
      // Keep plain-text paste inside code blocks untouched.
      if (editor.isActive('codeBlock')) return false
      const html = event.clipboardData?.getData('text/html') || ''
      const plain = event.clipboardData?.getData('text/plain') || ''
      if (!html && !plain && (!items || items.length === 0)) {
        // On Windows WebView2, copying a local video/image file in File Explorer
        // and pressing Ctrl+V often yields an empty clipboardData; delegate to
        // Flutter's native CF_HDROP clipboard reader.
        post({ type: 'paste-clipboard-files' })
        return false
      }
      if (html && /<table\b/i.test(html)) {
        const sanitized = sanitizePastedHtmlTables(html)
        if (sanitized.changed) {
          event.preventDefault()
          editor.chain().focus().insertContent(sanitized.html).run()
          return true
        }
      }
      if (plain && looksLikeMarkdown(plain)) {
        event.preventDefault()
        const converted = markdownToEditorHtml(plain)
        editor.chain().focus().insertContent(converted).run()
        return true
      }
      return false
    },
    handleKeyDown(_view, event) {
      if (isComposingNow() || event.isComposing || event.keyCode === 229) {
        return false
      }
      setEditorBlurred(false)
      hideCommentTooltip()
      if (!event.shiftKey && ['ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown', 'Home', 'End', 'PageUp', 'PageDown', 'Escape'].includes(event.key)) {
        lastFormatSelection = null
        formatBookmark = null
        hideSelectionBubble()
      }
      if (annotationsEnabled && (event.ctrlKey || event.metaKey) && event.altKey && event.key.toLowerCase() === 'm') {
        const info = inspectCommentSelection(resolveActiveOrCachedSelection())
        if (info.status !== 'empty') {
          event.preventDefault()
          hideSelectionBubble()
          if (info.status === 'existing' && info.exactIds.length > 0) {
            post({ type: 'comment-open', id: info.exactIds[0], ids: info.exactIds })
          } else {
            const text = window.recordingEditor.captureCommentSelection()
            if (text && text.trim()) post({ type: 'comment-add-request', text })
          }
          return true
        }
      }
      if ((event.ctrlKey || event.metaKey) && event.altKey && event.key.toLowerCase() === 't') {
        const captured = window.recordingEditor.captureTranslationSelection()
        if (captured && captured.text && captured.text.trim()) {
          event.preventDefault()
          window.recordingEditor.dismissSelectionChrome()
          post({
            type: 'translate-request',
            text: captured.text,
            context: captured.context || '',
            markedContext: captured.markedContext || '',
            prefix: captured.prefix || '',
            suffix: captured.suffix || '',
          })
          return true
        }
      }
      if (event.key === 'Backspace' && removeBlankBeforeTable(event)) return true
      if (['Backspace', 'Delete'].includes(event.key) && protectAdjacentImage(event.key === 'Backspace', event)) return true
      if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === 's') {
        event.preventDefault()
        post({ type: 'save' })
        return true
      }
      return false
    },
    handleDOMEvents: {
      drop(_view, event) {
        const files = event.dataTransfer?.files
        if (!files || files.length === 0) return false
        for (const file of files) {
          if (isVideoFileCandidate(file, file.type)) {
            event.preventDefault()
            event.stopPropagation()
            forwardVideoFileToHost(file, file.type)
            return true
          }
        }
        return false
      },
      click(view, event) {
        if (event.target !== view.dom || isComposingNow()) return false
        for (const table of view.dom.querySelectorAll(':scope > table, :scope > .tableWrapper > table')) {
          const box = table.getBoundingClientRect()
          if (event.clientY < box.top - 18 || event.clientY >= box.top) continue
          const at = tableStart(Selection.near(view.state.doc.resolve(view.posAtDOM(table, 0))))
          if (at != null) return beforeTable(at)
        }
        return false
      },
      beforeinput(_view, event) {
        if (resumeScrollLock || initialRestoreLock) {
          cancelResumeScrollOnUserInteraction()
        }
        if (
          isComposingNow() ||
          event.isComposing ||
          event.inputType === 'insertCompositionText' ||
          event.inputType === 'deleteCompositionText'
        ) {
          return false
        }
        const wasBlurred = editorBlurred
        setEditorBlurred(false)
        if (wasBlurred) post({ type: 'focus-change', focused: true })
        if (event.inputType === 'deleteContentBackward' && removeBlankBeforeTable(event)) return true
        return ['deleteContentBackward', 'deleteContentForward'].includes(event.inputType) && protectAdjacentImage(event.inputType === 'deleteContentBackward', event)
      },
      focus() {
        setEditorBlurred(false)
        if (resumeScrollLock) {
          applyResumeScrollLock({ scheduleFollowupRaf: true })
        }
        post({ type: 'focus-change', focused: true })
        return false
      },
      blur() {
        if (domComposing) {
          domComposing = false
          emitComposingState(false)
        }
        if (pendingUpdateAfterComposition || updateEmitTimer !== null) {
          pendingUpdateAfterComposition = false
          flushPendingUpdatePost()
        }
        rememberFormatSelection({ fromBlur: true })
        setEditorBlurred(true)
        hideSelectionBubble()
        hideCommentTooltip()
        post({ type: 'focus-change', focused: false })
        return false
      },
    },
  },
  onCreate: () => post({ type: 'ready' }),
  onUpdate: ({ transaction }) => {
    if (transaction?.getMeta?.('recordingSkipUpdate')) {
      return
    }
    if (isComposingNow()) {
      pendingUpdateAfterComposition = true
      return
    }
    hideCommentTooltip()
    scheduleUpdatePost()
  },
  onSelectionUpdate: () => {
    if (isComposingNow()) {
      pendingStateAfterComposition = true
      if (isTouchOrMobileContext() && (!editor.state.selection.empty || hasLiveDomSelectionInEditor())) {
        scheduleTouchSelectionMenu(280)
      }
      return
    }
    rememberFormatSelection()
    scheduleSelectionBubble()
    postStateIfChanged()
  },
})

function currentScrollTop() {
  const root = document.scrollingElement || document.documentElement
  return Math.max(0, window.scrollY || root?.scrollTop || document.body?.scrollTop || 0)
}

function currentLayoutViewportHeight() {
  const root = document.scrollingElement || document.documentElement
  return Math.max(0, Math.round(window.innerHeight || root?.clientHeight || 0))
}

function currentEffectiveViewportHeight() {
  const layoutH = currentLayoutViewportHeight()
  const vvH = window.visualViewport && typeof window.visualViewport.height === 'number'
    ? Math.round(window.visualViewport.height)
    : 0
  if (vvH > 0 && layoutH > 0) return Math.min(layoutH, vvH)
  return vvH || layoutH
}

function maxScrollTop() {
  const root = document.scrollingElement || document.documentElement
  const editorEl = document.getElementById('editor')
  const total = Math.max(
    root ? root.scrollHeight : 0,
    document.body ? document.body.scrollHeight : 0,
    editorEl ? editorEl.scrollHeight : 0,
  )
  return Math.max(0, total - currentLayoutViewportHeight())
}

function syncObservedViewportBaseline() {
  const vh = currentEffectiveViewportHeight()
  const y = Math.round(currentScrollTop())
  if (lastObservedViewportH <= 0) {
    lastObservedViewportH = vh
    lastObservedScrollY = y
    return
  }
  if (vh > lastObservedViewportH) {
    recordViewportExpansion(vh, y)
    return
  }
  lastObservedViewportH = vh
  if (!applyingResumeScroll && !resumeScrollLock) {
    lastObservedScrollY = y
  }
}

function recordViewportExpansion(nextVh, currentY, { fromResize = false } = {}) {
  const now = Date.now()
  const maxY = Math.round(maxScrollTop())
  const clampedByExpand =
    lastObservedScrollY > currentY + 1 &&
    (maxY === 0 || currentY >= maxY - 4)
  if (fromResize || clampedByExpand || (nextVh - lastObservedViewportH >= 20 && lastObservedScrollY > 0)) {
    if (!preExpandViewport || now - preExpandViewport.lastExpandAt > 3000) {
      preExpandViewport = {
        scrollY: Math.max(lastObservedScrollY, currentY),
        viewportHeight: lastObservedViewportH,
        capturedAt: now,
        lastExpandAt: now,
      }
    } else {
      preExpandViewport.lastExpandAt = now
      if (lastObservedScrollY > preExpandViewport.scrollY) {
        preExpandViewport.scrollY = lastObservedScrollY
      }
    }
  }
  if (clampedByExpand) {
    lastViewportExpandAt = now
  }
  lastObservedViewportH = nextVh
  lastObservedScrollY = currentY
  return clampedByExpand
}

function resolveBestScrollSnapshot() {
  const currentY = Math.round(currentScrollTop())
  const currentVh = currentEffectiveViewportHeight()
  const now = Date.now()
  if (
    preExpandViewport &&
    now - preExpandViewport.lastExpandAt <= 3000 &&
    currentVh > preExpandViewport.viewportHeight + 10
  ) {
    return {
      scrollY: Math.max(currentY, preExpandViewport.scrollY),
      viewportHeight: preExpandViewport.viewportHeight,
    }
  }
  return {
    scrollY: currentY,
    viewportHeight: currentVh,
  }
}

function currentViewportWidth() {
  const root = document.scrollingElement || document.documentElement
  return Math.max(0, Math.round(window.innerWidth || root?.clientWidth || 0))
}

function clampUnit(value) {
  if (typeof value !== 'number' || !Number.isFinite(value)) return 0
  return Math.max(0, Math.min(1, value))
}

function normalizeAnchorText(raw) {
  return String(raw || '').replace(/\s+/g, ' ').trim().slice(0, 48)
}

function proseMirrorBlocks() {
  const pm = editor?.view?.dom
  if (!pm || !pm.children || !pm.children.length) return []
  return Array.from(pm.children)
}

function hasMeasurableBlockLayout(blocks) {
  if (!blocks.length) return false
  const probes = [0, Math.floor(blocks.length / 2), blocks.length - 1]
  for (const idx of probes) {
    try {
      const r = blocks[idx].getBoundingClientRect()
      if (r && (r.height > 0.5 || r.bottom > 0.5 || r.top < -0.5)) return true
    } catch {}
  }
  return false
}

function captureBlockAnchor() {
  const blocks = proseMirrorBlocks()
  if (!hasMeasurableBlockLayout(blocks)) {
    return { anchorIndex: null, anchorOffsetRatio: 0, anchorText: '' }
  }
  let lo = 0
  let hi = blocks.length - 1
  let found = blocks.length - 1
  while (lo <= hi) {
    const mid = (lo + hi) >> 1
    let bottom = 0
    try { bottom = blocks[mid].getBoundingClientRect().bottom } catch {}
    if (bottom >= 2) {
      found = mid
      hi = mid - 1
    } else {
      lo = mid + 1
    }
  }
  const el = blocks[found]
  let offsetRatio = 0
  try {
    const r = el.getBoundingClientRect()
    if (r.height > 1) {
      offsetRatio = clampUnit((0 - r.top) / r.height)
    }
  } catch {}
  return {
    anchorIndex: found,
    anchorOffsetRatio: Number(offsetRatio.toFixed(4)),
    anchorText: normalizeAnchorText(el.textContent),
  }
}

function captureReadingPosition() {
  const snap = resolveBestScrollSnapshot()
  const rawMax = Math.round(maxScrollTop())
  const scrollY = Math.max(0, Math.round(snap.scrollY))
  const maxScrollY = Math.max(rawMax, scrollY)
  const ratio = maxScrollY > 0 ? Number(clampUnit(scrollY / maxScrollY).toFixed(4)) : 0
  const atBottom = maxScrollY > 24 && (maxScrollY - scrollY) <= 32
  const anchor = captureBlockAnchor()
  return {
    scrollY,
    maxScrollY,
    ratio,
    atBottom,
    anchorIndex: anchor.anchorIndex,
    anchorOffsetRatio: anchor.anchorOffsetRatio,
    anchorText: anchor.anchorText,
    viewportWidth: currentViewportWidth(),
    viewportHeight: snap.viewportHeight,
  }
}

function emitReadingPositionNow({ force = false } = {}) {
  if (positionIdleTimer !== null) {
    clearTimeout(positionIdleTimer)
    positionIdleTimer = null
  }
  if (initialRestoreLock && !force) return false
  const pos = captureReadingPosition()
  const key = `${pos.scrollY}|${pos.maxScrollY}|${pos.atBottom ? 1 : 0}|${pos.anchorIndex ?? ''}`
  if (!force && key === lastEmittedPositionKey) return false
  lastEmittedPositionKey = key
  post({ type: 'reading-position', position: pos })
  return true
}

function scheduleReadingPositionEmit(delayMs = 180) {
  if (initialRestoreLock) return
  if (positionIdleTimer !== null) clearTimeout(positionIdleTimer)
  positionIdleTimer = setTimeout(() => {
    positionIdleTimer = null
    emitReadingPositionNow()
  }, delayMs)
}

function hasRestorableReadingPosition(pos) {
  if (!pos || typeof pos !== 'object') return false
  if (pos.atBottom === true) return true
  if (typeof pos.scrollY === 'number' && Number.isFinite(pos.scrollY) && pos.scrollY > 4) return true
  if (typeof pos.ratio === 'number' && Number.isFinite(pos.ratio) && pos.ratio > 0.002) return true
  if (typeof pos.anchorIndex === 'number' && Number.isFinite(pos.anchorIndex) && pos.anchorIndex > 0) return true
  return false
}

function findAnchorScrollTop(pos) {
  if (!pos || typeof pos.anchorIndex !== 'number' || !Number.isFinite(pos.anchorIndex) || pos.anchorIndex < 0) {
    return null
  }
  const blocks = proseMirrorBlocks()
  if (!hasMeasurableBlockLayout(blocks)) return null
  const wantText = normalizeAnchorText(pos.anchorText)
  const rawIdx = Math.min(blocks.length - 1, Math.max(0, Math.round(pos.anchorIndex)))
  let chosen = null
  const textMatches = (el) => {
    if (!wantText) return true
    const cur = normalizeAnchorText(el?.textContent)
    if (!cur) return false
    if (cur === wantText) return true
    const probe = wantText.slice(0, 24)
    return cur.startsWith(probe) || wantText.startsWith(cur.slice(0, 24))
  }
  if (textMatches(blocks[rawIdx])) {
    chosen = blocks[rawIdx]
  } else if (wantText) {
    for (let dist = 1; dist <= 30; dist++) {
      const before = rawIdx - dist
      if (before >= 0 && textMatches(blocks[before])) {
        chosen = blocks[before]
        break
      }
      const after = rawIdx + dist
      if (after < blocks.length && textMatches(blocks[after])) {
        chosen = blocks[after]
        break
      }
    }
  }
  if (!chosen) return null
  try {
    const r = chosen.getBoundingClientRect()
    const offset = clampUnit(typeof pos.anchorOffsetRatio === 'number' ? pos.anchorOffsetRatio : 0) * Math.max(0, r.height)
    return Math.max(0, Math.round(currentScrollTop() + r.top + offset))
  } catch {
    return null
  }
}

function hasPendingEditorImages() {
  const imgs = document.querySelectorAll?.('#editor img')
  if (!imgs || !imgs.length) return false
  for (const img of imgs) {
    if (!img.complete) return true
  }
  return false
}

function computeTargetReadingScrollY(pos) {
  const curMax = Math.round(maxScrollTop())
  if (curMax <= 0) return 0
  if (pos.atBottom === true) return curMax
  const curVw = currentViewportWidth()
  const savedVw = typeof pos.viewportWidth === 'number' && Number.isFinite(pos.viewportWidth) ? pos.viewportWidth : 0
  const savedMax = typeof pos.maxScrollY === 'number' && Number.isFinite(pos.maxScrollY) ? pos.maxScrollY : 0
  const savedY = typeof pos.scrollY === 'number' && Number.isFinite(pos.scrollY) ? Math.max(0, pos.scrollY) : 0
  const savedRatio = typeof pos.ratio === 'number' && Number.isFinite(pos.ratio) ? clampUnit(pos.ratio) : 0
  const widthChanged = savedVw > 0 && curVw > 0 && Math.abs(curVw - savedVw) > 48
  const heightChangedSignificantly = savedMax > 0 && Math.abs(curMax - savedMax) > Math.max(80, savedMax * 0.12)
  if (widthChanged || heightChangedSignificantly) {
    const anchored = findAnchorScrollTop(pos)
    if (anchored !== null) {
      return Math.max(0, Math.min(anchored, curMax))
    }
    if (widthChanged && savedRatio > 0 && !hasPendingEditorImages()) {
      return Math.max(0, Math.min(Math.round(savedRatio * curMax), curMax))
    }
  }
  if (savedY > 0) {
    return Math.max(0, Math.min(Math.round(savedY), curMax))
  }
  if (savedRatio > 0) {
    return Math.max(0, Math.min(Math.round(savedRatio * curMax), curMax))
  }
  const anchored = findAnchorScrollTop(pos)
  if (anchored !== null) {
    return Math.max(0, Math.min(anchored, curMax))
  }
  return 0
}

function clearInitialRestoreLock({ userCancelled = false, emitDone = false } = {}) {
  const lock = initialRestoreLock
  if (!lock) return
  if (lock.settleTimer !== null) clearTimeout(lock.settleTimer)
  if (lock.expireTimer !== null) clearTimeout(lock.expireTimer)
  if (Array.isArray(lock.rafIds) && typeof window.cancelAnimationFrame === 'function') {
    for (const id of lock.rafIds) {
      try { window.cancelAnimationFrame(id) } catch {}
    }
  }
  if (Array.isArray(lock.imgCleanups)) {
    for (const fn of lock.imgCleanups) {
      try { fn() } catch {}
    }
  }
  if (lock.resizeObserver) {
    try { lock.resizeObserver.disconnect() } catch {}
  }
  initialRestoreLock = null
  if (emitDone) {
    const y = Math.round(currentScrollTop())
    const maxY = Math.round(maxScrollTop())
    lastScrollY = y
    lastObservedScrollY = y
    post({ type: 'reading-position-restored', y, max: maxY, userCancelled: Boolean(userCancelled) })
  }
}

function needsFurtherInitialRestore(lock) {
  if (!lock) return false
  if (hasPendingEditorImages()) return true
  if (lock.pos.atBottom === true) return true
  const savedY = typeof lock.pos.scrollY === 'number' && Number.isFinite(lock.pos.scrollY) ? lock.pos.scrollY : 0
  if (savedY > 4 && Math.round(maxScrollTop()) < Math.round(savedY) - 4) return true
  return false
}

function applyInitialRestoreNow(lock) {
  if (!lock || initialRestoreLock !== lock) return false
  if (Date.now() > lock.expiresAt) {
    clearInitialRestoreLock({ userCancelled: false, emitDone: true })
    return false
  }
  const targetY = computeTargetReadingScrollY(lock.pos)
  setScrollTopImmediate(targetY)
  const actualY = Math.round(currentScrollTop())
  lastScrollY = actualY
  lastObservedScrollY = actualY
  if (lock.settleTimer !== null) {
    clearTimeout(lock.settleTimer)
    lock.settleTimer = null
  }
  const delay = needsFurtherInitialRestore(lock) ? 320 : 180
  lock.settleTimer = setTimeout(() => {
    if (initialRestoreLock === lock) {
      clearInitialRestoreLock({ userCancelled: false, emitDone: true })
    }
  }, delay)
  return true
}

function startInitialRestoreLock(pos, { durationMs = 1800 } = {}) {
  clearInitialRestoreLock({ userCancelled: false, emitDone: false })
  if (positionIdleTimer !== null) {
    clearTimeout(positionIdleTimer)
    positionIdleTimer = null
  }
  if (!hasRestorableReadingPosition(pos)) {
    setScrollTopImmediate(0)
    lastScrollY = 0
    lastObservedScrollY = 0
    return false
  }
  const lock = {
    pos: { ...pos },
    expiresAt: Date.now() + durationMs,
    settleTimer: null,
    expireTimer: null,
    rafIds: [],
    imgCleanups: [],
    resizeObserver: null,
  }
  initialRestoreLock = lock
  const imgs = document.querySelectorAll?.('#editor img')
  if (imgs && imgs.length) {
    for (const img of imgs) {
      if (img.complete) continue
      const onImgSettled = () => {
        if (initialRestoreLock === lock) applyInitialRestoreNow(lock)
      }
      img.addEventListener('load', onImgSettled, { once: true })
      img.addEventListener('error', onImgSettled, { once: true })
      lock.imgCleanups.push(() => {
        img.removeEventListener('load', onImgSettled)
        img.removeEventListener('error', onImgSettled)
      })
    }
  }
  const editorEl = document.getElementById('editor')
  if (editorEl && typeof window.ResizeObserver === 'function') {
    try {
      let lastH = editorEl.scrollHeight || 0
      const ro = new window.ResizeObserver(() => {
        if (initialRestoreLock !== lock) return
        const nextH = editorEl.scrollHeight || 0
        if (Math.abs(nextH - lastH) >= 2) {
          lastH = nextH
          applyInitialRestoreNow(lock)
        }
      })
      ro.observe(editorEl)
      lock.resizeObserver = ro
    } catch {}
  }
  lock.expireTimer = setTimeout(() => {
    if (initialRestoreLock === lock) {
      clearInitialRestoreLock({ userCancelled: false, emitDone: true })
    }
  }, durationMs)
  applyInitialRestoreNow(lock)
  if (typeof window.requestAnimationFrame === 'function') {
    const raf1 = window.requestAnimationFrame(() => {
      if (initialRestoreLock !== lock) return
      applyInitialRestoreNow(lock)
      const raf2 = window.requestAnimationFrame(() => {
        if (initialRestoreLock !== lock) return
        applyInitialRestoreNow(lock)
      })
      lock.rafIds.push(raf2)
    })
    lock.rafIds.push(raf1)
  }
  return true
}

function clearResumeScrollLock() {
  if (!resumeScrollLock) return
  if (resumeScrollLock.settleTimer !== null) {
    clearTimeout(resumeScrollLock.settleTimer)
  }
  if (resumeScrollLock.expireTimer !== null) {
    clearTimeout(resumeScrollLock.expireTimer)
  }
  if (Array.isArray(resumeScrollLock.rafIds) && typeof window.cancelAnimationFrame === 'function') {
    for (const id of resumeScrollLock.rafIds) {
      try { window.cancelAnimationFrame(id) } catch {}
    }
  }
  resumeScrollLock = null
}

function cancelResumeScrollOnUserInteraction() {
  if (!resumeScrollLock && !initialRestoreLock && !preExpandViewport && !hiddenScrollSnapshot) {
    return
  }
  clearResumeScrollLock()
  if (initialRestoreLock) {
    clearInitialRestoreLock({ userCancelled: true, emitDone: true })
  }
  preExpandViewport = null
  hiddenScrollSnapshot = null
  lastObservedViewportH = currentEffectiveViewportHeight()
  lastObservedScrollY = Math.round(currentScrollTop())
}

function isResumeViewportPending(lock) {
  if (!lock || !lock.awaitingViewportShrink) return false
  const vh = currentEffectiveViewportHeight()
  if (lock.targetViewportH > 0 && vh > lock.targetViewportH + 20) {
    return true
  }
  const maxY = Math.round(maxScrollTop())
  if (maxY > 0 && maxY < lock.targetScrollY - 1) {
    return true
  }
  return false
}

function desiredLockedScrollTop(lock) {
  const maxY = Math.round(maxScrollTop())
  if (maxY > 0) {
    return Math.max(0, Math.min(lock.targetScrollY, maxY))
  }
  return Math.max(0, lock.targetScrollY)
}

function setScrollTopImmediate(targetY) {
  const target = Math.max(0, Math.round(targetY))
  const root = document.scrollingElement || document.documentElement
  applyingResumeScroll = true
  try {
    try { window.scrollTo({ top: target, left: 0, behavior: 'auto' }) } catch {}
    try { if (root && Math.round(root.scrollTop) !== target) root.scrollTop = target } catch {}
    try { if (document.body && Math.round(document.body.scrollTop) !== target) document.body.scrollTop = target } catch {}
  } finally {
    applyingResumeScroll = false
  }
  lastObservedScrollY = Math.round(currentScrollTop())
}

function applyResumeScrollLock({ scheduleFollowupRaf = false } = {}) {
  const lock = resumeScrollLock
  if (!lock) return false
  const now = Date.now()
  if (now > lock.expiresAt) {
    clearResumeScrollLock()
    return false
  }
  const desiredY = desiredLockedScrollTop(lock)
  const currentY = Math.round(currentScrollTop())
  if (Math.abs(currentY - desiredY) > 0) {
    setScrollTopImmediate(lock.targetScrollY)
  } else {
    lastObservedScrollY = currentY
  }
  lock.lastApplyAt = now
  const pending = isResumeViewportPending(lock)
  if (!pending && lock.settleTimer === null) {
    lock.settleTimer = setTimeout(() => {
      if (resumeScrollLock === lock) {
        clearResumeScrollLock()
      }
    }, lock.settleMs)
  }
  if (scheduleFollowupRaf && typeof window.requestAnimationFrame === 'function') {
    const id = window.requestAnimationFrame(() => {
      if (resumeScrollLock !== lock) return
      lock.rafIds = lock.rafIds.filter(item => item !== id)
      const nextDesired = desiredLockedScrollTop(lock)
      if (Math.abs(Math.round(currentScrollTop()) - nextDesired) > 1) {
        setScrollTopImmediate(lock.targetScrollY)
        lock.lastApplyAt = Date.now()
      }
    })
    lock.rafIds.push(id)
  }
  return true
}

function startResumeScrollLock(snapshot, { durationMs = 2000, settleMs = 320 } = {}) {
  clearResumeScrollLock()
  if (!snapshot || typeof snapshot.scrollY !== 'number') return false
  const targetScrollY = Math.max(0, Math.round(snapshot.scrollY))
  const targetViewportH = typeof snapshot.viewportHeight === 'number' ? Math.max(0, Math.round(snapshot.viewportHeight)) : 0
  const currentVh = currentEffectiveViewportHeight()
  const maxY = Math.round(maxScrollTop())
  const awaitingViewportShrink =
    (targetViewportH > 0 && currentVh > targetViewportH + 20) ||
    (maxY > 0 && maxY < targetScrollY - 1)
  const lock = {
    targetScrollY,
    targetViewportH,
    awaitingViewportShrink,
    expiresAt: Date.now() + durationMs,
    lastApplyAt: Date.now(),
    settleMs,
    settleTimer: null,
    expireTimer: null,
    rafIds: [],
  }
  lock.expireTimer = setTimeout(() => {
    if (resumeScrollLock === lock) {
      clearResumeScrollLock()
    }
  }, durationMs)
  resumeScrollLock = lock
  applyResumeScrollLock({ scheduleFollowupRaf: awaitingViewportShrink })
  return true
}

function handleViewportResize() {
  const vh = currentEffectiveViewportHeight()
  const y = Math.round(currentScrollTop())
  if (initialRestoreLock) {
    lastObservedViewportH = vh
    applyInitialRestoreNow(initialRestoreLock)
    return
  }
  if (lastObservedViewportH <= 0) {
    lastObservedViewportH = vh
    lastObservedScrollY = y
    if (resumeScrollLock) applyResumeScrollLock({ scheduleFollowupRaf: true })
    return
  }
  if (vh > lastObservedViewportH) {
    recordViewportExpansion(vh, y, { fromResize: true })
    return
  }
  const shrunk = vh < lastObservedViewportH - 20
  lastObservedViewportH = vh
  if (resumeScrollLock) {
    applyResumeScrollLock({ scheduleFollowupRaf: true })
    return
  }
  if (shrunk) {
    preExpandViewport = null
  }
  if (!applyingResumeScroll) {
    lastObservedScrollY = y
  }
  if (isTouchOrMobileContext() && (!editor.state.selection.empty || hasLiveDomSelectionInEditor())) {
    scheduleTouchSelectionMenu(240, { hideCurrent: false })
  }
}

function emitScroll() {
  scrollRaf = null
  const now = Date.now()
  if (applyingResumeScroll || initialRestoreLock || now - lastViewportExpandAt <= 240 || (resumeScrollLock && isResumeViewportPending(resumeScrollLock))) {
    return
  }
  const y = Math.round(currentScrollTop())
  const delta = y - lastScrollY
  if (Math.abs(delta) < 4 && y > 8) return
  lastScrollY = y
  const maxY = Math.round(maxScrollTop())
  const ratio = maxY > 0 ? Number(clampUnit(y / maxY).toFixed(4)) : 0
  const atBottom = maxY > 24 && (maxY - y) <= 32
  post({
    type: 'scroll',
    y,
    delta,
    max: maxY,
    ratio,
    atBottom,
    vh: currentEffectiveViewportHeight(),
    vw: currentViewportWidth(),
    userDriven: true,
  })
  scheduleReadingPositionEmit()
}

window.addEventListener('scroll', () => {
  const vh = currentEffectiveViewportHeight()
  const y = Math.round(currentScrollTop())
  let clampedByExpand = false
  if (lastObservedViewportH <= 0) {
    lastObservedViewportH = vh
  } else if (vh > lastObservedViewportH) {
    clampedByExpand = recordViewportExpansion(vh, y)
    if (clampedByExpand) return
  } else {
    lastObservedViewportH = vh
  }
  if (applyingResumeScroll) return
  if (initialRestoreLock) {
    return
  }
  if (resumeScrollLock) {
    const lock = resumeScrollLock
    const pending = isResumeViewportPending(lock)
    const withinGuardWindow = lock.awaitingViewportShrink && Date.now() - lock.lastApplyAt <= 260
    const desiredY = desiredLockedScrollTop(lock)
    if (pending || (withinGuardWindow && Math.abs(y - desiredY) > 1)) {
      if (Math.abs(y - desiredY) > 1) {
        applyResumeScrollLock()
      }
      return
    }
  }
  lastObservedScrollY = y
  hideSelectionBubble()
  hideCommentTooltip()
  if (isTouchOrMobileContext() && (!editor.state.selection.empty || hasLiveDomSelectionInEditor())) {
    scheduleTouchSelectionMenu(240, { hideCurrent: false })
  }
  if (Date.now() - lastViewportExpandAt <= 240) return
  if (scrollRaf !== null) return
  if (typeof window.requestAnimationFrame === 'function') {
    scrollRaf = window.requestAnimationFrame(emitScroll)
  } else {
    emitScroll()
  }
}, { passive: true })

window.addEventListener('resize', handleViewportResize, { passive: true })
if (window.visualViewport && typeof window.visualViewport.addEventListener === 'function') {
  window.visualViewport.addEventListener('resize', handleViewportResize, { passive: true })
}
window.addEventListener('focus', () => {
  if (resumeScrollLock) {
    applyResumeScrollLock({ scheduleFollowupRaf: true })
  }
})
for (const evt of ['touchstart', 'touchmove', 'wheel', 'keydown', 'compositionstart']) {
  window.addEventListener(evt, cancelResumeScrollOnUserInteraction, { passive: true, capture: true })
}
document.addEventListener('visibilitychange', () => {
  if (document.visibilityState === 'hidden') {
    hiddenScrollSnapshot = resolveBestScrollSnapshot()
    if (!initialRestoreLock) emitReadingPositionNow()
  } else if (document.visibilityState === 'visible') {
    if (resumeScrollLock) {
      applyResumeScrollLock({ scheduleFollowupRaf: true })
    } else if (hiddenScrollSnapshot && !resumeCaretState) {
      const snap = hiddenScrollSnapshot
      hiddenScrollSnapshot = null
      if (Math.abs(Math.round(currentScrollTop()) - snap.scrollY) > 2) {
        startResumeScrollLock(snap, { durationMs: 600, settleMs: 120 })
      }
    }
  }
})

window.recordingEditor = {
  captureFormatSelection() {
    const selection = editor.state.selection.empty ? cachedFormatSelection() : editor.state.selection
    if (!selection) { formatBookmark = null; return false }
    if (selection.empty) { formatBookmark = null; return false }
    formatBookmark = {bookmark:selection.getBookmark(), text:editor.state.doc.textBetween(selection.from, selection.to, '\n')}
    return true
  },
  setTextColor(color) {
    if (color !== null && !['red','orange','green','blue','purple','gray'].includes(color)) return false
    return applySelectionStyle('color', color)
  },
  setHighlight(highlight) {
    if (highlight !== null && !['yellow','green','blue','pink'].includes(highlight)) return false
    return applySelectionStyle('highlight', highlight)
  },
  setFontFamily(font) {
    const clean = font === null || font === undefined ? null : String(font).trim()
    return applyTextFormat('fontFamily', clean || null)
  },
  setFontSize(size) {
    if (size === null || size === undefined || size === '') return applyTextFormat('fontSize', null)
    const num = Number(size)
    if (!Number.isFinite(num) || num < 6 || num > 120) return false
    return applyTextFormat('fontSize', String(Math.round(num * 10) / 10))
  },
  setAlign(align) {
    const valid = ['left', 'center', 'right', 'justify'].includes(align) ? align : null
    const chain = formatChain()
    if (editor.isActive('heading')) {
      chain.updateAttributes('heading', { textAlign: valid }).run()
    } else {
      chain.updateAttributes('paragraph', { textAlign: valid }).run()
    }
    post(state())
    return true
  },
  setDocxChrome(options) {
    const opts = options || {}
    document.documentElement.dataset.docMode = opts.enabled ? 'docx' : 'note'
    const fontStack = opts.defaultFont ? resolveFontStack(opts.defaultFont) : ''
    document.documentElement.style.setProperty('--doc-font', fontStack || DEFAULT_DOC_FONT)
    const headerBar = document.getElementById('docx-header-bar')
    const headerText = document.getElementById('docx-header-text')
    const headerTag = document.getElementById('docx-header-tag')
    const footerBar = document.getElementById('docx-footer-bar')
    const footerText = document.getElementById('docx-footer-text')
    const footerTag = document.getElementById('docx-footer-tag')
    const isZh = document.documentElement.lang === 'zh-CN'
    if (headerTag) headerTag.textContent = isZh ? '页眉' : 'Header'
    if (footerTag) footerTag.textContent = isZh ? '页脚' : 'Footer'
    const headers = Array.isArray(opts.headers) ? opts.headers.filter(Boolean) : []
    const footers = Array.isArray(opts.footers) ? opts.footers.filter(Boolean) : []
    if (headerBar && headerText) {
      if (opts.enabled && headers.length) {
        headerText.textContent = headers.join('  ·  ')
        headerBar.hidden = false
      } else {
        headerText.textContent = ''
        headerBar.hidden = true
      }
    }
    if (footerBar && footerText) {
      if (opts.enabled && footers.length) {
        footerText.textContent = footers.join('  ·  ')
        footerBar.hidden = false
      } else {
        footerText.textContent = ''
        footerBar.hidden = true
      }
    }
    return true
  },
  captureResumeCaret() {
    const sel = resolveActiveOrCachedSelection()
    const snap = resolveBestScrollSnapshot()
    resumeCaretState = {
      bookmark: sel.getBookmark(),
      scrollY: snap.scrollY,
      viewportHeight: snap.viewportHeight,
    }
    resumeScrollState = null
    hiddenScrollSnapshot = null
    return Boolean(editor.view.hasFocus() || !editorBlurred)
  },
  captureResumeScroll() {
    resumeScrollState = resolveBestScrollSnapshot()
    hiddenScrollSnapshot = null
    return true
  },
  prepareResumeViewport() {
    const saved = resumeCaretState || resumeScrollState
    if (!saved || typeof saved.scrollY !== 'number') return false
    return startResumeScrollLock(saved, { durationMs: 2200, settleMs: 320 })
  },
  syncResumeViewport() {
    if (!resumeScrollLock) return false
    return applyResumeScrollLock({ scheduleFollowupRaf: true })
  },
  restoreResumeScroll() {
    const saved = resumeScrollState || hiddenScrollSnapshot
    resumeScrollState = null
    hiddenScrollSnapshot = null
    if (!saved || typeof saved.scrollY !== 'number') return false
    return startResumeScrollLock(saved, { durationMs: 600, settleMs: 120 })
  },
  restoreResumeCaret() {
    setEditorBlurred(false)
    const saved = resumeCaretState
    let target = null
    if (saved?.bookmark) {
      try { target = saved.bookmark.resolve(editor.state.doc) } catch {}
    }
    if (!target) target = cachedCaretSelection() || editor.state.selection
    try {
      if (target) {
        editor.view.dispatch(editor.state.tr.setSelection(target))
      }
    } catch {}
    try {
      editor.view.dom.focus({ preventScroll: true })
    } catch {
      try { editor.view.dom.focus() } catch {}
    }
    try {
      // Use ProseMirror view.focus() (focusPreventScroll + selectionToDOM) instead of
      // Tiptap editor.commands.focus(), which on Android invokes view.dom.focus() without
      // preventScroll and schedules a rAF scrollIntoView() that drifts the viewport.
      editor.view.focus()
    } catch {}
    if (saved && typeof saved.scrollY === 'number') {
      startResumeScrollLock(saved, { durationMs: 2200, settleMs: 320 })
    }
    post(state())
    post({ type: 'focus-change', focused: true })
    return true
  },
  setAnnotationsEnabled(enabled) {
    annotationsEnabled = Boolean(enabled)
    if (!annotationsEnabled) {
      hideSelectionBubble()
      hideCommentTooltip()
    }
    return annotationsEnabled
  },
  setContextMenuEnabled(enabled) {
    contextMenuEnabled = Boolean(enabled)
    cancelTouchSelectionMenu()
    hideContextMenu()
    contextMenuBookmark = null
    return contextMenuEnabled
  },
  openTouchSelectionMenuNow() {
    return openTouchSelectionMenuNow()
  },
  setCommentPreviews(map) {
    commentPreviews = Object.create(null)
    if (map && typeof map === 'object') {
      for (const [k, v] of Object.entries(map)) {
        if (typeof v === 'string' && v.trim()) commentPreviews[k] = v.trim()
      }
    }
    return true
  },
  captureCommentSelection() {
    const selection = editor.state.selection.empty ? cachedFormatSelection() : editor.state.selection
    if (!selection || selection.empty) { commentBookmark = null; return '' }
    const text = editor.state.doc.textBetween(selection.from, selection.to, '\n')
    if (!text.trim()) { commentBookmark = null; return '' }
    commentBookmark = { bookmark: selection.getBookmark(), text }
    return text
  },
  captureCommentAnchorContext() {
    let selection = null
    if (commentBookmark) {
      try {
        const resolved = commentBookmark.bookmark.resolve(editor.state.doc)
        if (!resolved.empty && editor.state.doc.textBetween(resolved.from, resolved.to, '\n') === commentBookmark.text) {
          selection = resolved
        }
      } catch {}
    }
    if (!selection) {
      selection = editor.state.selection.empty ? cachedFormatSelection() : editor.state.selection
    }
    if (!selection || selection.empty) return { text: '', prefix: '', suffix: '' }
    const doc = editor.state.doc
    const text = doc.textBetween(selection.from, selection.to, '\n')
    if (!text.trim()) return { text: '', prefix: '', suffix: '' }
    commentBookmark = { bookmark: selection.getBookmark(), text }
    const prefix = doc.textBetween(Math.max(0, selection.from - 96), selection.from, '\n', ' ').slice(-96)
    const suffix = doc.textBetween(selection.to, Math.min(doc.content.size, selection.to + 96), '\n', ' ').slice(0, 96)
    return { text, prefix, suffix }
  },
  captureTranslationSelection() {
    const selection = editor.state.selection.empty ? cachedFormatSelection() : editor.state.selection
    if (!selection || selection.empty) { commentBookmark = null; return { text: '', context: '', markedContext: '', prefix: '', suffix: '' } }
    const doc = editor.state.doc
    const text = doc.textBetween(selection.from, selection.to, '\n')
    if (!text.trim()) { commentBookmark = null; return { text: '', context: '', markedContext: '', prefix: '', suffix: '' } }
    commentBookmark = { bookmark: selection.getBookmark(), text }
    const details = extractSelectionContextDetails(selection, text)
    const prefix = doc.textBetween(Math.max(0, selection.from - 96), selection.from, '\n', ' ').slice(-96)
    const suffix = doc.textBetween(selection.to, Math.min(doc.content.size, selection.to + 96), '\n', ' ').slice(0, 96)
    return { text, context: details.context, markedContext: details.markedContext, prefix, suffix }
  },
  dismissSelectionChrome() {
    cancelTouchSelectionMenu()
    hideSelectionBubble()
    hideCommentTooltip()
    hideContextMenu()
    lastFormatSelection = null
    formatBookmark = null
    setEditorBlurred(true)
    try {
      if (!editor.state.selection.empty) {
        const collapsed = Selection.near(editor.state.doc.resolve(editor.state.selection.to))
        editor.view.dispatch(editor.state.tr.setSelection(collapsed))
      }
      lastCaretBookmark = editor.state.selection.getBookmark()
    } catch {
      lastCaretBookmark = null
    }
    // Blur synchronously instead of calling Tiptap's editor.commands.blur(),
    // which schedules an uncancellable requestAnimationFrame that can blur
    // and wipe a freshly created selection on the next frame.
    try { editor.view.dom.blur() } catch {}
    try {
      const active = document.activeElement
      if (active && active !== document.body && typeof active.blur === 'function') {
        active.blur()
      }
    } catch {}
    try {
      const sel = window.getSelection?.()
      if (sel && sel.rangeCount > 0) sel.removeAllRanges()
    } catch {}
    post(state())
    post({ type: 'focus-change', focused: false })
    return true
  },
  replaceCommentSelection(replacement) {
    if (!commentBookmark || typeof replacement !== 'string' || !replacement.length) return false
    let selection
    try { selection = commentBookmark.bookmark.resolve(editor.state.doc) } catch { return false }
    if (selection.empty || editor.state.doc.textBetween(selection.from, selection.to, '\n') !== commentBookmark.text) return false
    editor.view.dispatch(closeHistory(editor.state.tr))
    let tr = editor.state.tr.insertText(replacement, selection.from, selection.to)
    commentBookmark = null
    setEditorBlurred(false)
    hideSelectionBubble()
    hideCommentTooltip()
    editor.view.dispatch(tr)
    editor.view.dispatch(closeHistory(editor.state.tr))
    editor.view.focus()
    rememberFormatSelection()
    post(state())
    return true
  },
  canApplyComment() {
    let selection = null
    if (commentBookmark) {
      try {
        const resolved = commentBookmark.bookmark.resolve(editor.state.doc)
        if (!resolved.empty && editor.state.doc.textBetween(resolved.from, resolved.to, '\n') === commentBookmark.text) {
          selection = resolved
        }
      } catch {}
    }
    if (!selection) {
      selection = editor.state.selection.empty ? cachedFormatSelection() : editor.state.selection
    }
    const info = inspectCommentSelection(selection)
    if (info.status === 'empty') return 'empty'
    if (info.status === 'existing' && info.id) return `existing:${info.id}`
    if (info.status === 'overlap') return `overlap:${info.ids.join(',')}`
    return 'ok'
  },
  applyComment(id, options = null) {
    if (!commentBookmark || !COMMENT_ID_RE.test(id)) return false
    const skipUpdate = Boolean(options && options.emitUpdate === false)
    let selection
    try { selection = commentBookmark.bookmark.resolve(editor.state.doc) } catch { return false }
    if (selection.empty || editor.state.doc.textBetween(selection.from, selection.to, '\n') !== commentBookmark.text) return false
    const type = editor.schema.marks.recordingStyle
    if (!skipUpdate) editor.view.dispatch(closeHistory(editor.state.tr))
    let tr = editor.state.tr.setSelection(selection)
    editor.state.doc.nodesBetween(selection.from, selection.to, (node, pos) => {
      if (!node.isText) return
      const old = node.marks.find(mark => mark.type === type)
      const existingIds = parseCommentIds(old?.attrs?.comment)
      const nextComment = serializeCommentIds([...existingIds, id])
      const attrs = { ...(old?.attrs || {}), comment: nextComment }
      const from = Math.max(pos, selection.from)
      const to = Math.min(pos + node.nodeSize, selection.to)
      tr = tr.removeMark(from, to, type)
      tr = tr.addMark(from, to, type.create(attrs))
    })
    if (skipUpdate) {
      tr = tr.setMeta('addToHistory', false).setMeta('recordingSkipUpdate', true)
    }
    commentBookmark = null
    setEditorBlurred(false)
    hideSelectionBubble()
    editor.view.dispatch(tr)
    if (!skipUpdate) editor.view.dispatch(closeHistory(editor.state.tr))
    editor.view.focus()
    rememberFormatSelection()
    post(state())
    return true
  },
  hydrateComments(items) {
    if (!Array.isArray(items) || !items.length) return 0
    const type = editor.schema.marks.recordingStyle
    if (!type) return 0
    const existingIds = new Set()
    const segments = []
    let fullText = ''
    let prevTextblock = null
    editor.state.doc.descendants((node, pos, parent) => {
      if (node.isTextblock && parent && prevTextblock !== null && prevTextblock !== node) {
        fullText += '\n'
      }
      if (node.isTextblock) prevTextblock = node
      if (!node.isText || !node.text) return
      node.marks?.forEach(mark => {
        if (mark.type === type && mark.attrs.comment) {
          for (const cid of parseCommentIds(mark.attrs.comment)) existingIds.add(cid)
        }
      })
      const start = fullText.length
      fullText += node.text
      segments.push({ start, end: fullText.length, docFrom: pos })
    })
    if (!fullText || !segments.length) return 0
    const commonSuffixLen = (a, b) => {
      const limit = Math.min(a.length, b.length)
      let n = 0
      while (n < limit && a[a.length - 1 - n] === b[b.length - 1 - n]) n++
      return n
    }
    const commonPrefixLen = (a, b) => {
      const limit = Math.min(a.length, b.length)
      let n = 0
      while (n < limit && a[n] === b[n]) n++
      return n
    }
    let tr = editor.state.tr
    let attachedCount = 0
    for (const raw of items) {
      if (!raw || typeof raw !== 'object') continue
      const id = String(raw.id || '').trim()
      const quote = typeof raw.quote === 'string' ? raw.quote : ''
      if (!COMMENT_ID_RE.test(id) || !quote.trim()) continue
      if (existingIds.has(id)) { attachedCount++; continue }
      const prefix = typeof raw.prefix === 'string' ? raw.prefix : ''
      const suffix = typeof raw.suffix === 'string' ? raw.suffix : ''
      const candidates = []
      let fromIdx = 0
      while (candidates.length < 200) {
        const hit = fullText.indexOf(quote, fromIdx)
        if (hit < 0) break
        candidates.push(hit)
        fromIdx = hit + Math.max(1, quote.length)
      }
      if (!candidates.length) continue
      let bestStart = candidates[0]
      if (candidates.length > 1 && (prefix || suffix)) {
        let bestScore = -1
        for (const start of candidates) {
          const before = prefix ? fullText.slice(Math.max(0, start - prefix.length), start) : ''
          const after = suffix ? fullText.slice(start + quote.length, start + quote.length + suffix.length) : ''
          let score = 0
          if (prefix) {
            score += commonSuffixLen(before, prefix)
            if (before === prefix) score += 24
          }
          if (suffix) {
            score += commonPrefixLen(after, suffix)
            if (after === suffix) score += 24
          }
          if (score > bestScore) {
            bestScore = score
            bestStart = start
          }
        }
      }
      const matchEnd = bestStart + quote.length
      let touched = false
      for (const seg of segments) {
        if (seg.end <= bestStart) continue
        if (seg.start >= matchEnd) break
        const from = seg.docFrom + (Math.max(bestStart, seg.start) - seg.start)
        const to = seg.docFrom + (Math.min(matchEnd, seg.end) - seg.start)
        if (to <= from) continue
        const ranges = []
        tr.doc.nodesBetween(from, to, (node, pos) => {
          if (!node.isText) return
          const rFrom = Math.max(pos, from)
          const rTo = Math.min(pos + node.nodeSize, to)
          if (rTo <= rFrom) return
          const old = node.marks?.find(m => m.type === type)
          const ids = parseCommentIds(old?.attrs?.comment)
          const nextComment = serializeCommentIds([...ids, id])
          ranges.push({ rFrom, rTo, attrs: { ...(old?.attrs || {}), comment: nextComment } })
        })
        for (const r of ranges) {
          tr = tr.removeMark(r.rFrom, r.rTo, type)
          tr = tr.addMark(r.rFrom, r.rTo, type.create(r.attrs))
          touched = true
        }
      }
      if (touched) {
        existingIds.add(id)
        attachedCount++
      }
    }
    if (tr.docChanged) {
      tr = tr.setMeta('addToHistory', false).setMeta('recordingSkipUpdate', true)
      editor.view.dispatch(tr)
    }
    return attachedCount
  },
  focusComment(id) {
    if (!id || !COMMENT_ID_RE.test(id)) return false
    if (initialRestoreLock) clearInitialRestoreLock({ userCancelled: true, emitDone: true })
    hideSelectionBubble()
    hideCommentTooltip()
    const all = document?.querySelectorAll?.('[data-recording-comment]')
    const nodes = all
      ? Array.from(all).filter(el => parseCommentIds(el.getAttribute('data-recording-comment')).includes(id))
      : []
    if (!nodes.length) return false
    const first = nodes[0]
    try {
      first.scrollIntoView?.({ behavior: 'smooth', block: 'center' })
    } catch {
      try { first.scrollIntoView?.() } catch {}
    }
    nodes.forEach(el => {
      el.classList?.remove('recording-comment-flash')
      void el.offsetWidth
      el.classList?.add('recording-comment-flash')
      setTimeout(() => el.classList?.remove('recording-comment-flash'), 1450)
    })
    scheduleReadingPositionEmit(260)
    return true
  },
  commentIds() {
    const ids = new Set()
    editor.state.doc.descendants(node => {
      node.marks?.forEach(mark => {
        if (mark.type.name === 'recordingStyle' && mark.attrs.comment) {
          for (const id of parseCommentIds(mark.attrs.comment)) ids.add(id)
        }
      })
    })
    return Array.from(ids)
  },
  commentAnchors() {
    return computeCommentAnchors()
  },
  reassignComment(id, options = null) {
    if (!commentBookmark || !COMMENT_ID_RE.test(id)) return false
    const skipUpdate = Boolean(options && options.emitUpdate === false)
    let selection
    try { selection = commentBookmark.bookmark.resolve(editor.state.doc) } catch { return false }
    if (selection.empty || editor.state.doc.textBetween(selection.from, selection.to, '\n') !== commentBookmark.text) return false
    const type = editor.schema.marks.recordingStyle
    let tr = editor.state.tr
    editor.state.doc.descendants((node, pos) => {
      if (!node.isText) return
      const mark = node.marks.find(m => m.type === type && parseCommentIds(m.attrs.comment).includes(id))
      if (!mark) return
      const remaining = parseCommentIds(mark.attrs.comment).filter(item => item !== id)
      const nextComment = serializeCommentIds(remaining)
      tr = tr.removeMark(pos, pos + node.nodeSize, type)
      if (mark.attrs.color || mark.attrs.highlight || nextComment) {
        tr = tr.addMark(pos, pos + node.nodeSize, type.create({ ...mark.attrs, comment: nextComment }))
      }
    })
    tr.doc.nodesBetween(selection.from, selection.to, (node, pos) => {
      if (!node.isText) return
      const old = node.marks.find(m => m.type === type)
      const existingIds = parseCommentIds(old?.attrs?.comment)
      const nextComment = serializeCommentIds([...existingIds, id])
      const from = Math.max(pos, selection.from)
      const to = Math.min(pos + node.nodeSize, selection.to)
      tr = tr.removeMark(from, to, type)
      tr = tr.addMark(from, to, type.create({ ...(old?.attrs || {}), comment: nextComment }))
    })
    if (skipUpdate) {
      tr = tr.setMeta('addToHistory', false).setMeta('recordingSkipUpdate', true)
    }
    commentBookmark = null
    editor.view.dispatch(tr.scrollIntoView())
    post(state())
    return true
  },
  removeComment(id, options = null) {
    const skipUpdate = Boolean(options && options.emitUpdate === false)
    const type = editor.schema.marks.recordingStyle
    let tr = editor.state.tr
    editor.state.doc.descendants((node, pos) => {
      if (!node.isText) return
      const mark = node.marks.find(m => m.type === type && parseCommentIds(m.attrs.comment).includes(id))
      if (!mark) return
      const remaining = parseCommentIds(mark.attrs.comment).filter(item => item !== id)
      const nextComment = serializeCommentIds(remaining)
      tr = tr.removeMark(pos, pos + node.nodeSize, type)
      if (mark.attrs.color || mark.attrs.highlight || nextComment) {
        tr = tr.addMark(pos, pos + node.nodeSize, type.create({ ...mark.attrs, comment: nextComment }))
      }
    })
    if (tr.docChanged) {
      if (skipUpdate) {
        tr = tr.setMeta('addToHistory', false).setMeta('recordingSkipUpdate', true)
      }
      editor.view.dispatch(tr)
    }
    hideCommentTooltip()
    post(state())
    return true
  },
  hideContextMenu() {
    hideContextMenu()
    contextMenuBookmark = null
    return true
  },
  insertClipboardText(rawText) {
    if (typeof rawText !== 'string' || !rawText.length) return false
    const target = resolveContextMenuSelection() || editor.state.selection
    contextMenuBookmark = null
    scanBookmark = null
    setEditorBlurred(false)
    hideContextMenu()
    editor.view.dispatch(closeHistory(editor.state.tr))
    let tr = editor.state.tr.setSelection(target)
    editor.view.dispatch(tr)
    if (!editor.isActive('codeBlock') && looksLikeMarkdown(rawText)) {
      const converted = markdownToEditorHtml(rawText)
      const ok = editor.chain().focus().insertContent(converted).run()
      editor.view.dispatch(closeHistory(editor.state.tr))
      if (ok) post(state())
      return ok
    }
    const normalized = rawText.replace(/\r\n?/g, '\n')
    const lines = normalized.split('\n')
    let inserted = false
    if (lines.length === 1 || editor.isActive('codeBlock')) {
      editor.view.dispatch(editor.state.tr.insertText(normalized, target.from, target.to).scrollIntoView())
      editor.view.focus()
      inserted = true
    } else {
      const inline = []
      lines.forEach((line, i) => {
        if (i) inline.push({ type: 'hardBreak' })
        if (line) inline.push({ type: 'text', text: line })
      })
      inserted = editor.chain().focus().insertContent(inline).run()
    }
    editor.view.dispatch(closeHistory(editor.state.tr))
    if (inserted) post(state())
    return inserted
  },
  scrollToEdge(edge) {
    if (edge !== 'top' && edge !== 'bottom') return false
    cancelResumeScrollOnUserInteraction()
    const root = document.scrollingElement || document.documentElement
    const editorEl = document.getElementById('editor')
    const target = edge === 'top'
      ? 0
      : Math.max(
          root.scrollHeight,
          document.body ? document.body.scrollHeight : 0,
          editorEl ? editorEl.scrollHeight : 0,
        )
    window.scrollTo({ top: target, left: 0, behavior: 'auto' })
    root.scrollTop = target
    if (document.body) document.body.scrollTop = target
    lastScrollY = target
    lastObservedScrollY = Math.round(currentScrollTop())
    emitReadingPositionNow({ force: true })
    return true
  },
  captureReadingPosition() {
    return captureReadingPosition()
  },
  restoreReadingPosition(position) {
    if (!position || typeof position !== 'object') return false
    if (!hasRestorableReadingPosition(position)) {
      clearInitialRestoreLock({ userCancelled: false, emitDone: false })
      setScrollTopImmediate(0)
      lastScrollY = 0
      lastObservedScrollY = 0
      return true
    }
    return startInitialRestoreLock(position)
  },
  captureScanSelection() {
    scanBookmark = editor.state.selection.getBookmark()
    return true
  },
  removeImage(at, vaultSrc) {
    hideImageActionPopover()
    const node = editor.state.doc.nodeAt(at)
    if (!node || node.type.name !== 'image' || node.attrs.vaultSrc !== vaultSrc) return false
    editor.view.dispatch(closeHistory(editor.state.tr))
    const removed = editor.chain().deleteRange({from: at, to: at + node.nodeSize}).run()
    editor.view.dispatch(closeHistory(editor.state.tr))
    return removed
  },
  replaceImageWithHtml(at, vaultSrc, html) {
    hideImageActionPopover()
    const clean = typeof html === 'string' ? html.trim() : ''
    if (!clean) return false
    const node = editor.state.doc.nodeAt(at)
    if (!node || node.type.name !== 'image' || node.attrs.vaultSrc !== vaultSrc) return false
    setEditorBlurred(false)
    editor.view.dispatch(closeHistory(editor.state.tr))
    const replaced = editor.chain().focus().insertContentAt({from: at, to: at + node.nodeSize}, clean).run()
    editor.view.dispatch(closeHistory(editor.state.tr))
    if (replaced) post(state())
    return replaced
  },
  insertHtmlAfterImage(at, vaultSrc, html) {
    hideImageActionPopover()
    const clean = typeof html === 'string' ? html.trim() : ''
    if (!clean) return false
    const node = editor.state.doc.nodeAt(at)
    if (!node || node.type.name !== 'image' || node.attrs.vaultSrc !== vaultSrc) return false
    setEditorBlurred(false)
    editor.view.dispatch(closeHistory(editor.state.tr))
    const inserted = editor.chain().focus().insertContentAt(at + node.nodeSize, clean).run()
    editor.view.dispatch(closeHistory(editor.state.tr))
    if (inserted) post(state())
    return inserted
  },
  closeImageMenu() {
    hideImageActionPopover()
    return true
  },
  insertImages(images) {
    if (!images.length) return false
    let selection
    try { selection = (scanBookmark || editor.state.selection.getBookmark()).resolve(editor.state.doc) }
    catch { return false }
    let at = selection.to
    const $at = editor.state.doc.resolve(at)
    if ($at.depth > 1) at = $at.after(1)
    const nodes = images.map(({src, vaultSrc, alt}) => ({type:'image', attrs:{src, vaultSrc, alt:alt || ''}}))
    editor.view.dispatch(closeHistory(editor.state.tr))
    const inserted = editor.chain().insertContentAt(at, nodes).focus().run()
    scanBookmark = null
    editor.view.dispatch(closeHistory(editor.state.tr))
    return inserted
  },
  insertVideos(videos) {
    if (!Array.isArray(videos) || !videos.length) return false
    let selection
    try { selection = (scanBookmark || editor.state.selection.getBookmark()).resolve(editor.state.doc) }
    catch { return false }
    let at = selection.to
    const $at = editor.state.doc.resolve(at)
    if ($at.depth > 1) at = $at.after(1)
    const nodes = videos.map(({ src, vaultSrc, title }) => ({
      type: 'video',
      attrs: { src, vaultSrc, title: title || '' },
    }))
    editor.view.dispatch(closeHistory(editor.state.tr))
    const inserted = editor.chain().insertContentAt(at, nodes).focus().run()
    scanBookmark = null
    editor.view.dispatch(closeHistory(editor.state.tr))
    return inserted
  },
  removeVideo(at, vaultSrc) {
    const node = editor.state.doc.nodeAt(at)
    if (!node || node.type.name !== 'video' || (vaultSrc && node.attrs.vaultSrc !== vaultSrc)) return false
    editor.view.dispatch(closeHistory(editor.state.tr))
    const removed = editor.chain().deleteRange({ from: at, to: at + node.nodeSize }).run()
    editor.view.dispatch(closeHistory(editor.state.tr))
    return removed
  },
  insertScanText(text, append = false) {
    if (!text) return false
    const lines = String(text).replace(/\r\n?/g, '\n').split('\n')
    const paragraphs = lines.map(line => ({ type: 'paragraph', content: line ? [{type:'text', text:line}] : [] }))
    let at = editor.state.doc.content.size
    if (!append) {
      // A selected range is retained: insertion is after the selection, not replacement.
      try { at = (scanBookmark || editor.state.selection.getBookmark()).resolve(editor.state.doc).to }
      catch { return false }
    }
    const inline = []
    lines.forEach((line, i) => {
      if (i) inline.push({type:'hardBreak'})
      if (line) inline.push({type:'text', text:line})
    })
    const content = !append && editor.state.doc.resolve(at).parent.inlineContent ? inline : paragraphs
    scanBookmark = null
    editor.view.dispatch(closeHistory(editor.state.tr))
    const inserted = editor.chain().insertContentAt(at, content).focus().run()
    editor.view.dispatch(closeHistory(editor.state.tr))
    return inserted
  },
  setHtml(html, restorePosition = null) {
    miniMapTarget = null
    formatBookmark = null
    lastFormatSelection = null
    lastCaretBookmark = null
    resumeCaretState = null
    resumeScrollState = null
    hiddenScrollSnapshot = null
    preExpandViewport = null
    lastEmittedPositionKey = ''
    lastPostedStateJson = ''
    domComposing = false
    pendingUpdateAfterComposition = false
    pendingStateAfterComposition = false
    emitComposingState(false)
    if (updateEmitTimer !== null) {
      clearTimeout(updateEmitTimer)
      updateEmitTimer = null
    }
    clearResumeScrollLock()
    clearInitialRestoreLock({ userCancelled: false, emitDone: false })
    if (positionIdleTimer !== null) {
      clearTimeout(positionIdleTimer)
      positionIdleTimer = null
    }
    setEditorBlurred(false)
    hideSelectionBubble()
    hideCommentTooltip()
    hideImageActionPopover()
    hideContextMenu()
    contextMenuBookmark = null
    editor.commands.setContent(html && html.trim() ? html : '<p></p>', { emitUpdate: false })
    if (hasRestorableReadingPosition(restorePosition)) {
      startInitialRestoreLock(restorePosition)
    } else {
      syncObservedViewportBaseline()
    }
    postStateIfChanged({ force: true })
  },
  isComposing() {
    return isComposingNow()
  },
  getHtml() {
    return editor.getHTML()
  },
  focus(position = 'end') {
    if (initialRestoreLock) clearInitialRestoreLock({ userCancelled: true, emitDone: true })
    setEditorBlurred(false)
    editor.commands.focus(position === 'start' ? 'start' : 'end')
    post({ type: 'focus-change', focused: true })
  },
  blur() {
    rememberFormatSelection({ fromBlur: true })
    setEditorBlurred(true)
    hideSelectionBubble()
    hideCommentTooltip()
    hideImageActionPopover()
    hideContextMenu()
    contextMenuBookmark = null
    // Blur synchronously instead of calling Tiptap's editor.commands.blur(),
    // which schedules an uncancellable requestAnimationFrame that can blur
    // and wipe a freshly created selection on the next frame.
    try { editor.view.dom.blur() } catch {}
    try {
      const active = document.activeElement
      if (active && active !== document.body && typeof active.blur === 'function') {
        active.blur()
      }
    } catch {}
    try {
      const sel = window.getSelection?.()
      if (sel && sel.rangeCount > 0) sel.removeAllRanges()
    } catch {}
    post({ type: 'focus-change', focused: false })
    return true
  },
  bold() { formatChain().toggleBold().run() },
  italic() { formatChain().toggleItalic().run() },
  underline() { formatChain().toggleUnderline().run() },
  strike() { formatChain().toggleStrike().run() },
  paragraph() { formatChain().setParagraph().run() },
  heading(level) { formatChain().toggleHeading({ level: Number(level) }).run() },
  bullet() { formatChain().toggleBulletList().run() },
  ordered() { formatChain().toggleOrderedList().run() },
  task() { formatChain().toggleTaskList().run() },
  quote() { formatChain().toggleBlockquote().run() },
  rule() { formatChain().setHorizontalRule().run() },
  sink() {
    const itemType = hasAncestor(resolveActiveOrCachedSelection(), 'taskItem') ? 'taskItem' : 'listItem'
    formatChain().sinkListItem(itemType).run()
  },
  lift() {
    const itemType = hasAncestor(resolveActiveOrCachedSelection(), 'taskItem') ? 'taskItem' : 'listItem'
    formatChain().liftListItem(itemType).run()
  },
  table() {
    if (hasAncestor(tableSelection(), 'table')) return beforeTable()
    return formatChain().insertTable({ rows: 3, cols: 3, withHeaderRow: false }).run()
  },
  beforeTable,
  miniMap() { editMiniMap() },
  finishMiniMap,
  addRow() { return changeTable(addRowAfter) },
  addColumn() { return changeTable(addColumnAfter) },
  deleteRow() { return changeTable(deleteRow) },
  deleteColumn() { return changeTable(deleteColumn) },
  setTableStyle(style) {
    const clean = String(style || '').trim().toLowerCase()
    if (!TABLE_STYLES.includes(clean)) return false
    const target = tableSelection()
    const at = tableStart(target)
    if (at == null) return false
    const tableNode = editor.state.doc.nodeAt(at)
    if (!tableNode || tableNode.type.name !== 'table') return false
    const nextVal = clean === 'modern' ? null : clean
    lastFormatSelection = formatBookmark = null
    setEditorBlurred(false)
    editor.view.dispatch(closeHistory(editor.state.tr))
    const tr = editor.state.tr.setNodeMarkup(at, undefined, {
      ...tableNode.attrs,
      tableStyle: nextVal,
    })
    editor.view.dispatch(tr)
    editor.view.dispatch(closeHistory(editor.state.tr))
    editor.view.focus()
    post(state())
    return true
  },
  deleteTableAt(at) {
    if (editor.state.doc.nodeAt(at)?.type.name !== 'table') return false
    return editor.chain().setTextSelection(at + 4).deleteTable().focus().run()
  },
  undo() { editor.chain().focus().undo().run() },
  redo() { editor.chain().focus().redo().run() },
  link(href) {
    const chain = formatChain().extendMarkRange('link')
    if (!href) chain.unsetLink().run()
    else chain.setLink({ href }).run()
  },
  image(src, vaultSrc, alt) {
    const image = {
      type: 'image',
      attrs: { src, alt: alt || '', vaultSrc: vaultSrc || null },
    }
    // Markdown has no cell/list attachment model. Put block images after the
    // enclosing table/list so saving cannot silently discard them.
    const { $from } = resolveActiveOrCachedSelection()
    setEditorBlurred(false)
    if ($from.depth > 1) {
      editor.chain().focus().insertContentAt($from.after(1), image).run()
    } else {
      editor.chain().focus().insertContent(image).run()
    }
  },
  appendHtml(html) {
    setEditorBlurred(false)
    editor.chain().focus('end').insertContent(html).run()
  },
  selection() {
    const sel = resolveActiveOrCachedSelection()
    return sel.empty ? '' : editor.state.doc.textBetween(sel.from, sel.to, '\n')
  },
  theme(name) {
    document.documentElement.dataset.theme = name === 'dark' ? 'dark' : 'light'
  },
  imageResizeEnabled(enabled) {
    document.documentElement.dataset.imageResize = enabled ? 'true' : 'false'
  },
}

editor.on('transaction', ({ transaction }) => {
  if (!transaction.docChanged) return
  if (miniMapTarget) miniMapTarget.pos = transaction.mapping.map(miniMapTarget.pos)
  if (scanBookmark) scanBookmark = scanBookmark.map(transaction.mapping)
  if (formatBookmark) formatBookmark.bookmark = formatBookmark.bookmark.map(transaction.mapping)
  if (lastFormatSelection) {
    if (editor.state.selection.empty || isDocumentEmpty(editor.state.doc)) lastFormatSelection = null
    else lastFormatSelection.bookmark = lastFormatSelection.bookmark.map(transaction.mapping)
  }
  if (lastCaretBookmark) {
    if (isDocumentEmpty(editor.state.doc)) lastCaretBookmark = null
    else lastCaretBookmark = lastCaretBookmark.map(transaction.mapping)
  }
  if (resumeCaretState) {
    try { resumeCaretState.bookmark = resumeCaretState.bookmark.map(transaction.mapping) } catch { resumeCaretState = null }
  }
  if (commentBookmark) commentBookmark.bookmark = commentBookmark.bookmark.map(transaction.mapping)
  if (contextMenuBookmark?.bookmark) contextMenuBookmark.bookmark = contextMenuBookmark.bookmark.map(transaction.mapping)
})

function resolveContextMenuSelection() {
  if (contextMenuBookmark?.bookmark) {
    try {
      const resolved = contextMenuBookmark.bookmark.resolve(editor.state.doc)
      if (resolved) return resolved
    } catch {}
  }
  return null
}

function isPointInsideSelection(selection, clientX, clientY) {
  if (!selection || selection.empty) return false
  try {
    const domSel = window.getSelection?.()
    if (domSel && domSel.rangeCount > 0 && !domSel.isCollapsed) {
      const rects = domSel.getRangeAt(0).getClientRects?.()
      if (rects && rects.length > 0) {
        for (const r of rects) {
          if (clientX >= r.left - 4 && clientX <= r.right + 4 && clientY >= r.top - 4 && clientY <= r.bottom + 4) {
            return true
          }
        }
        return false
      }
    }
  } catch {}
  try {
    const hit = editor.view.posAtCoords?.({ left: clientX, top: clientY })
    if (hit && typeof hit.pos === 'number') {
      return hit.pos >= selection.from && hit.pos <= selection.to
    }
  } catch {}
  return true
}

function openUnifiedSelectionMenu({
  selection,
  x,
  y,
  anchorRect = null,
  showShortcuts = true,
  touchMode = false,
  layout = 'vertical',
  target = null,
}) {
  hideSelectionBubble()
  hideCommentTooltip()
  hideImageActionPopover()

  const selText = selection.empty ? '' : editor.state.doc.textBetween(selection.from, selection.to, '\n')
  const hasSelection = Boolean(!selection.empty && selText.trim())
  contextMenuBookmark = { bookmark: selection.getBookmark(), text: selText }
  if (hasSelection) {
    commentBookmark = { bookmark: selection.getBookmark(), text: selText }
  }
  const info = inspectCommentSelection(selection)
  const rawCommentAttr = target?.closest?.('[data-recording-comment]')?.getAttribute('data-recording-comment')
  const targetCommentIds = hasSelection ? info.exactIds : parseCommentIds(rawCommentAttr)
  const editable = editor.isEditable !== false
  const zh = isZhLocale()
  const items = []

  if (hasSelection) {
    if (annotationsEnabled) {
      items.push({
        id: 'annotate',
        label: zh ? '加批注' : 'Annotate',
        pillLabel: zh ? '批注' : 'Note',
        icon: 'annotate',
        accent: 'amber',
        shortcut: 'Ctrl+Alt+M',
      })
      if (info.status === 'existing' && targetCommentIds.length > 0) {
        items.push({
          id: 'view-comment',
          label: targetCommentIds.length > 1
            ? (zh ? `查看批注 (${targetCommentIds.length})` : `View (${targetCommentIds.length})`)
            : (zh ? '查看批注' : 'View Annotation'),
          pillLabel: zh ? '查看' : 'View',
          icon: 'viewComment',
        })
      }
    }
    items.push({
      id: 'translate',
      label: zh ? '翻译' : 'Translate',
      pillLabel: zh ? '翻译' : 'Translate',
      icon: 'translate',
      primary: true,
      shortcut: 'Ctrl+Alt+T',
    })
    if (editable) {
      items.push({
        id: 'text-color',
        label: zh ? '文字颜色' : 'Text Color',
        pillLabel: zh ? '颜色' : 'Color',
        icon: 'textColor',
      })
      items.push({
        id: 'highlight',
        label: zh ? '荧光标记' : 'Highlight',
        pillLabel: zh ? '荧光' : 'Highlight',
        icon: 'highlight',
      })
    }
    items.push({ divider: true })
  } else if (annotationsEnabled && targetCommentIds.length > 0) {
    items.push({
      id: 'view-comment',
      label: targetCommentIds.length > 1
        ? (zh ? `查看批注 (${targetCommentIds.length})` : `View (${targetCommentIds.length})`)
        : (zh ? '查看批注' : 'View Annotation'),
      icon: 'viewComment',
      accent: 'amber',
    })
    items.push({ divider: true })
  }

  if (hasSelection) {
    if (editable) {
      items.push({
        id: 'cut',
        label: zh ? '剪切' : 'Cut',
        icon: 'cut',
        shortcut: 'Ctrl+X',
      })
    }
    items.push({
      id: 'copy',
      label: zh ? '复制' : 'Copy',
      icon: 'copy',
      shortcut: 'Ctrl+C',
    })
  }
  if (editable) {
    items.push({
      id: 'paste',
      label: zh ? '粘贴' : 'Paste',
      icon: 'paste',
      shortcut: 'Ctrl+V',
    })
  }
  items.push({
    id: 'select-all',
    label: zh ? '全选' : 'Select All',
    icon: 'selectAll',
    shortcut: 'Ctrl+A',
  })

  const runCopy = () => {
    const sel = resolveContextMenuSelection() || editor.state.selection
    contextMenuBookmark = null
    if (!sel || sel.empty) return
    const text = editor.state.doc.textBetween(sel.from, sel.to, '\n')
    try { editor.view.dispatch(editor.state.tr.setSelection(sel)) } catch {}
    try { editor.view.focus() } catch {}
    let copied = false
    try {
      copied = typeof document.execCommand === 'function' && Boolean(document.execCommand('copy'))
    } catch {
      copied = false
    }
    if (!copied && text) {
      post({ type: 'clipboard-copy', text })
    }
    if (touchMode) {
      window.recordingEditor.dismissSelectionChrome()
    }
  }

  const runCut = () => {
    const sel = resolveContextMenuSelection() || editor.state.selection
    contextMenuBookmark = null
    if (!sel || sel.empty) return
    const text = editor.state.doc.textBetween(sel.from, sel.to, '\n')
    try { editor.view.dispatch(editor.state.tr.setSelection(sel)) } catch {}
    try { editor.view.focus() } catch {}
    let cutOk = false
    try {
      cutOk = typeof document.execCommand === 'function' && Boolean(document.execCommand('cut'))
    } catch {
      cutOk = false
    }
    if (!cutOk || !editor.state.selection.empty) {
      if (text) post({ type: 'clipboard-copy', text })
      editor.view.dispatch(closeHistory(editor.state.tr))
      editor.chain().focus().deleteRange({ from: sel.from, to: sel.to }).run()
      editor.view.dispatch(closeHistory(editor.state.tr))
      post(state())
    }
  }

  return showContextMenu({
    x,
    y,
    anchorRect,
    showShortcuts,
    touchMode,
    layout,
    ariaLabel: zh ? '编辑菜单' : 'Edit menu',
    items,
    onAction(actionId) {
      cancelTouchSelectionMenu()
      if (actionId === 'annotate') {
        const sel = resolveContextMenuSelection()
        if (sel && !sel.empty) {
          editor.view.dispatch(editor.state.tr.setSelection(sel))
        }
        const text = window.recordingEditor.captureCommentSelection()
        contextMenuBookmark = null
        if (text && text.trim()) post({ type: 'comment-add-request', text })
      } else if (actionId === 'view-comment') {
        contextMenuBookmark = null
        if (targetCommentIds.length) {
          post({ type: 'comment-open', id: targetCommentIds[0], ids: targetCommentIds.slice() })
        }
      } else if (actionId === 'translate') {
        const sel = resolveContextMenuSelection()
        if (sel && !sel.empty) {
          editor.view.dispatch(editor.state.tr.setSelection(sel))
        }
        const captured = window.recordingEditor.captureTranslationSelection()
        contextMenuBookmark = null
        window.recordingEditor.dismissSelectionChrome()
        if (captured && captured.text && captured.text.trim()) {
          post({
            type: 'translate-request',
            text: captured.text,
            context: captured.context || '',
            markedContext: captured.markedContext || '',
            prefix: captured.prefix || '',
            suffix: captured.suffix || '',
          })
        }
      } else if (actionId === 'text-color' || actionId === 'highlight') {
        const sel = resolveContextMenuSelection()
        if (sel && !sel.empty) {
          editor.view.dispatch(editor.state.tr.setSelection(sel))
        }
        contextMenuBookmark = null
        window.recordingEditor.captureFormatSelection()
        post({ type: actionId === 'text-color' ? 'mark-color-request' : 'mark-highlight-request' })
      } else if (actionId === 'copy') {
        runCopy()
      } else if (actionId === 'cut') {
        runCut()
      } else if (actionId === 'paste') {
        const sel = resolveContextMenuSelection()
        if (sel) {
          scanBookmark = sel.getBookmark()
          editor.view.dispatch(editor.state.tr.setSelection(sel))
        }
        post({ type: 'clipboard-paste' })
      } else if (actionId === 'select-all') {
        contextMenuBookmark = null
        setEditorBlurred(false)
        editor.commands.focus()
        editor.commands.selectAll()
        if (touchMode) {
          scheduleTouchSelectionMenu(120)
        }
        post(state())
      }
    },
  })
}

function handleEditorContextMenu(event) {
  if (isTouchOrMobileContext(event)) {
    // Never preventDefault on touch/mobile so Android/iOS native long-press
    // word selection and dual teardrop drag handles stay 100% intact.
    cancelTouchSelectionMenu()
    hideContextMenu()
    return
  }
  const target = event.target
  if (target?.closest?.('.recording-image-block, .recording-video-block, img[data-vault-src], video[data-vault-src], .mini-map, .map-viewer')) {
    return
  }
  event.preventDefault()
  event.stopPropagation()
  setEditorBlurred(false)

  let selection = editor.state.selection
  if (selection.empty) {
    const cached = cachedFormatSelection()
    if (cached && !cached.empty) selection = cached
  }
  const hasCoords = typeof event.clientX === 'number' && typeof event.clientY === 'number' && (event.clientX !== 0 || event.clientY !== 0)
  if (selection.empty) {
    if (hasCoords) {
      try {
        const hit = editor.view.posAtCoords?.({ left: event.clientX, top: event.clientY })
        if (hit && typeof hit.pos === 'number') {
          const next = Selection.near(editor.state.doc.resolve(hit.pos))
          editor.view.dispatch(editor.state.tr.setSelection(next))
          selection = editor.state.selection
        }
      } catch {}
    }
  } else if (hasCoords && !isPointInsideSelection(selection, event.clientX, event.clientY)) {
    try {
      const hit = editor.view.posAtCoords?.({ left: event.clientX, top: event.clientY })
      if (hit && typeof hit.pos === 'number') {
        const next = Selection.near(editor.state.doc.resolve(hit.pos))
        editor.view.dispatch(editor.state.tr.setSelection(next))
        selection = editor.state.selection
      }
    } catch {}
  }

  openUnifiedSelectionMenu({
    selection,
    x: event.clientX,
    y: event.clientY,
    showShortcuts: true,
    touchMode: false,
    target,
  })
}

const editorHostEl = document.getElementById('editor')
if (editorHostEl) {
  editorHostEl.addEventListener('pointerdown', (event) => {
    if (event.button === 2) return
    cancelResumeScrollOnUserInteraction()
    pointerSelecting = true
    lastFormatSelection = null
    formatBookmark = null
    setEditorBlurred(false)
    hideSelectionBubble()
    hideCommentTooltip()
    hideContextMenu()
    contextMenuBookmark = null
    post({ type: 'focus-change', focused: true })
    if (event.target === editorHostEl && !editor.view.hasFocus()) {
      editor.commands.focus('end')
    }
    setTimeout(() => post(state()), 0)
  })
  editorHostEl.addEventListener('contextmenu', handleEditorContextMenu)
} else {
  editor.view.dom.addEventListener('pointerdown', (event) => {
    if (event.button === 2) return
    cancelResumeScrollOnUserInteraction()
    pointerSelecting = true
    lastFormatSelection = null
    formatBookmark = null
    setEditorBlurred(false)
    hideSelectionBubble()
    hideCommentTooltip()
    hideContextMenu()
    contextMenuBookmark = null
    post({ type: 'focus-change', focused: true })
    setTimeout(() => post(state()), 0)
  })
  editor.view.dom.addEventListener('contextmenu', handleEditorContextMenu)
}

const onPointerEndOrCancel = (event) => {
  if (isEventInsideContextMenu(event)) return
  const wasSelecting = pointerSelecting
  pointerSelecting = false
  if (isTouchOrMobileContext() && event?.pointerType !== 'mouse') {
    const wasTouch = touchPointerActive
    touchPointerActive = false
    if (wasSelecting || wasTouch || !editor.state.selection.empty || hasLiveDomSelectionInEditor()) {
      scheduleTouchSelectionMenu(220)
    }
    return
  }
  if (!wasSelecting) return
  if (isTouchOrMobileContext()) {
    scheduleTouchSelectionMenu(220)
  }
}
window.addEventListener('pointerup', onPointerEndOrCancel, { passive: true, capture: true })
window.addEventListener('pointercancel', onPointerEndOrCancel, { passive: true, capture: true })

document.addEventListener('touchstart', (event) => {
  if (isEventInsideContextMenu(event)) return
  touchPointerActive = true
  lastTouchActivityAt = Date.now()
  cancelTouchSelectionMenu()
  if (isTouchOrMobileContext()) hideContextMenu()
}, { passive: true, capture: true })

document.addEventListener('touchmove', (event) => {
  if (isEventInsideContextMenu(event)) return
  if (touchPointerActive) {
    lastTouchActivityAt = Date.now()
  }
}, { passive: true, capture: true })

const onTouchEndOrCancel = (event) => {
  if (isEventInsideContextMenu(event)) return
  if (event?.touches && event.touches.length > 0) {
    lastTouchActivityAt = Date.now()
    return
  }
  if (!touchPointerActive && !pointerSelecting) return
  touchPointerActive = false
  pointerSelecting = false
  if (isTouchOrMobileContext()) {
    scheduleTouchSelectionMenu(220)
  }
}
document.addEventListener('touchend', onTouchEndOrCancel, { passive: true, capture: true })
document.addEventListener('touchcancel', onTouchEndOrCancel, { passive: true, capture: true })
window.addEventListener('touchend', onTouchEndOrCancel, { passive: true, capture: true })
window.addEventListener('touchcancel', onTouchEndOrCancel, { passive: true, capture: true })

document.addEventListener('selectionchange', () => {
  if (!isTouchOrMobileContext()) return
  if (isComposingNow() && editor.state.selection.empty && !hasLiveDomSelectionInEditor()) return
  scheduleTouchSelectionMenu(280)
})

const bubbleBtnEl = document.getElementById('recording-bubble-annotate')
const bubbleViewEl = document.getElementById('recording-bubble-view')
const bubbleTranslateEl = document.getElementById('recording-bubble-translate')
const preventBubbleFocusLoss = (event) => {
  event.preventDefault()
  event.stopPropagation()
}
if (bubbleBtnEl) {
  bubbleBtnEl.addEventListener('pointerdown', preventBubbleFocusLoss)
  bubbleBtnEl.addEventListener('mousedown', preventBubbleFocusLoss)
  bubbleBtnEl.addEventListener('click', (event) => {
    event.preventDefault()
    event.stopPropagation()
    hideSelectionBubble()
    hideCommentTooltip()
    const text = window.recordingEditor.captureCommentSelection()
    if (text && text.trim()) {
      post({ type: 'comment-add-request', text })
    }
  })
}
if (bubbleViewEl) {
  bubbleViewEl.addEventListener('pointerdown', preventBubbleFocusLoss)
  bubbleViewEl.addEventListener('mousedown', preventBubbleFocusLoss)
  bubbleViewEl.addEventListener('click', (event) => {
    event.preventDefault()
    event.stopPropagation()
    const openId = activeBubbleCommentId
    const openIds = activeBubbleCommentIds.slice()
    hideSelectionBubble()
    hideCommentTooltip()
    if (openId) {
      post({ type: 'comment-open', id: openId, ids: openIds.length ? openIds : [openId] })
    }
  })
}
if (bubbleTranslateEl) {
  bubbleTranslateEl.addEventListener('pointerdown', preventBubbleFocusLoss)
  bubbleTranslateEl.addEventListener('mousedown', preventBubbleFocusLoss)
  bubbleTranslateEl.addEventListener('click', (event) => {
    event.preventDefault()
    event.stopPropagation()
    const captured = window.recordingEditor.captureTranslationSelection()
    window.recordingEditor.dismissSelectionChrome()
    if (captured && captured.text && captured.text.trim()) {
      post({
        type: 'translate-request',
        text: captured.text,
        context: captured.context || '',
        markedContext: captured.markedContext || '',
        prefix: captured.prefix || '',
        suffix: captured.suffix || '',
      })
    }
  })
}
const bubbleColorEl = document.getElementById('recording-bubble-color')
const bubbleHighlightEl = document.getElementById('recording-bubble-highlight')
if (bubbleColorEl) {
  bubbleColorEl.addEventListener('pointerdown', preventBubbleFocusLoss)
  bubbleColorEl.addEventListener('mousedown', preventBubbleFocusLoss)
  bubbleColorEl.addEventListener('click', (event) => {
    event.preventDefault()
    event.stopPropagation()
    hideSelectionBubble()
    hideCommentTooltip()
    if (window.recordingEditor.captureFormatSelection()) {
      post({ type: 'mark-color-request' })
    }
  })
}
if (bubbleHighlightEl) {
  bubbleHighlightEl.addEventListener('pointerdown', preventBubbleFocusLoss)
  bubbleHighlightEl.addEventListener('mousedown', preventBubbleFocusLoss)
  bubbleHighlightEl.addEventListener('click', (event) => {
    event.preventDefault()
    event.stopPropagation()
    hideSelectionBubble()
    hideCommentTooltip()
    if (window.recordingEditor.captureFormatSelection()) {
      post({ type: 'mark-highlight-request' })
    }
  })
}

const hoverTargetEl = editorHostEl || editor.view.dom
if (hoverTargetEl) {
  hoverTargetEl.addEventListener('mouseover', (event) => {
    if (!annotationsEnabled || pointerSelecting || isCoarsePointer()) return
    const span = event.target?.closest?.('[data-recording-comment]')
    if (!span) return
    const ids = parseCommentIds(span.getAttribute('data-recording-comment'))
    if (!ids.length) return
    const key = ids.join(',')
    if (!ids.some(id => commentPreviews[id])) return
    if (activeTooltipId === key) return
    hideCommentTooltip()
    tooltipTimer = setTimeout(() => showCommentTooltip(span, ids), 180)
  })
  hoverTargetEl.addEventListener('mouseout', (event) => {
    const span = event.target?.closest?.('[data-recording-comment]')
    if (!span) return
    const related = event.relatedTarget?.closest?.('[data-recording-comment]')
    if (related && related.getAttribute('data-recording-comment') === span.getAttribute('data-recording-comment')) return
    hideCommentTooltip()
  })
}

window.addEventListener('blur', () => {
  pointerSelecting = false
  touchPointerActive = false
  if (domComposing) {
    domComposing = false
    emitComposingState(false)
  }
  if (pendingUpdateAfterComposition || updateEmitTimer !== null) {
    pendingUpdateAfterComposition = false
    flushPendingUpdatePost()
  }
  rememberFormatSelection({ fromBlur: true })
  if (!initialRestoreLock) emitReadingPositionNow()
  setEditorBlurred(true)
  cancelTouchSelectionMenu()
  hideSelectionBubble()
  hideCommentTooltip()
  hideContextMenu()
  post({ type: 'focus-change', focused: false })
})

document.addEventListener('compositionstart', () => {
  domComposing = true
  emitComposingState(true)
})

function finishComposition() {
  domComposing = false
  emitComposingState(false)
  setEditorBlurred(false)
  if (pendingUpdateAfterComposition) {
    pendingUpdateAfterComposition = false
    flushPendingUpdatePost()
  }
  pendingStateAfterComposition = false
  rememberFormatSelection()
  if (isTouchOrMobileContext() && (!editor.state.selection.empty || hasLiveDomSelectionInEditor())) {
    scheduleTouchSelectionMenu(220)
  }
  postStateIfChanged({ force: true })
}

document.addEventListener('compositionend', finishComposition)
document.addEventListener('compositioncancel', finishComposition)
