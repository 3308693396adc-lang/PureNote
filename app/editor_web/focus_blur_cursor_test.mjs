import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { JSDOM } from 'jsdom'
import vm from 'node:vm'

const indexHtml = readFileSync(new URL('./index.html', import.meta.url), 'utf8')
const dom = new JSDOM(indexHtml, {
  pretendToBeVisual: true,
  url: 'http://127.0.0.1/?theme=light',
})
const { window } = dom
const messages = []
window.RecordingBridge = {
  postMessage(raw) {
    try {
      messages.push(JSON.parse(raw))
    } catch {}
  },
}
window.Range.prototype.getClientRects = () => []
window.Range.prototype.getBoundingClientRect = () => ({ top: 0, bottom: 0, left: 0, right: 0, width: 0, height: 0 })

vm.runInContext(
  readFileSync(new URL('../assets/editor/editor.js', import.meta.url), 'utf8'),
  vm.createContext(window),
)

const api = window.recordingEditor
const view = window.document.querySelector('.tiptap').editor.view

// 1. CSS hides body caret when html[data-editor-blurred="true"] is active
assert.ok(
  indexHtml.includes('html[data-editor-blurred="true"] .ProseMirror') &&
    indexHtml.includes('caret-color: transparent'),
  'index.html must hide body caret while editor is blurred for title editing',
)

// 2. Calling blur() marks editor blurred, clears DOM selection ranges, and emits focus-change=false
api.setHtml('<p>正文第一行</p>')
api.focus('end')
assert.equal(window.document.documentElement.dataset.editorBlurred, 'false')

const range = window.document.createRange()
range.selectNodeContents(view.dom)
const domSel = window.getSelection()
domSel.removeAllRanges()
domSel.addRange(range)
assert.equal(domSel.rangeCount, 1)

messages.length = 0
assert.equal(api.blur(), true)
assert.equal(window.document.documentElement.dataset.editorBlurred, 'true')
assert.equal(window.getSelection().rangeCount, 0, 'blur() must clear DOM selection ranges to prevent lingering caret')
assert.ok(
  messages.some(m => m.type === 'focus-change' && m.focused === false),
  'blur() must notify Flutter with focus-change=false',
)

// 3. Tapping anywhere on #editor immediately clears blurred flag and emits focus-change=true
messages.length = 0
const hostEl = window.document.getElementById('editor')
hostEl.dispatchEvent(new window.Event('pointerdown', { bubbles: true }))
assert.equal(window.document.documentElement.dataset.editorBlurred, 'false')
assert.ok(
  messages.some(m => m.type === 'focus-change' && m.focused === true),
  'pointerdown on #editor must notify Flutter immediately so title TextField unfocuses',
)

// 4. focus('start') moves focus to start and emits focus-change=true
api.blur()
messages.length = 0
api.focus('start')
assert.equal(window.document.documentElement.dataset.editorBlurred, 'false')
assert.equal(view.state.selection.from, 1)
assert.ok(
  messages.some(m => m.type === 'focus-change' && m.focused === true),
  'focus("start") must notify Flutter with focus-change=true',
)

console.log('PASS: Editor focus/blur isolation prevents dual blinking cursors between title and body')
dom.window.close()
