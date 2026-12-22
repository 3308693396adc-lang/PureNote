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
window.scrollTo = (opts) => {
  if (typeof opts === 'object' && opts !== null) window.scrollY = opts.top || 0
}
Object.defineProperty(window, 'scrollY', { value: 0, writable: true, configurable: true })

vm.runInContext(
  readFileSync(new URL('../assets/editor/editor.js', import.meta.url), 'utf8'),
  vm.createContext(window),
)

const api = window.recordingEditor
const view = window.document.querySelector('.tiptap').editor.view
const select = (a, b = a) =>
  view.dispatch(view.state.tr.setSelection(view.state.selection.constructor.create(view.state.doc, a, b)))

// 1. Rich Word HTML: preserves original font family, font size, hex colors, alignment, shaded banner table & merged cells
const richWordHtml =
  '<table data-docx-tborder="#1E3A5F"><tbody>' +
  '<tr><td colspan="2" data-docx-bg="#1E3A5F" style="background-color:#1E3A5F">' +
  '<p data-align="center" style="text-align:center"><span data-recording-font="Times New Roman, 宋体" data-docx-size="16" data-docx-color="#FFFFFF"><strong>CET-6 DAY 2</strong></span></p>' +
  '</td></tr>' +
  '<tr><th data-docx-bg="#E8EEF5"><p><span data-recording-font="微软雅黑">中文提示</span></p></th>' +
  '<th data-docx-bg="#E8EEF5"><p><span data-recording-font="Times New Roman">英文表达</span></p></th></tr>' +
  '<tr><td rowspan="2"><p><span data-recording-font="楷体" data-docx-size="12">加剧认知偏见</span></p></td>' +
  '<td><p><span data-recording-font="Georgia" data-docx-color="#C00000">exacerbate</span></p></td></tr>' +
  '<tr><td><p><span data-recording-font="仿宋" data-docx-bg="#FFF3CD">cognitive bias</span></p></td></tr>' +
  '</tbody></table>'

api.setDocxChrome({
  enabled: true,
  headers: ['六级写译冲刺 · 页眉'],
  footers: ['第 1 页'],
  defaultFont: '宋体',
})
assert.equal(window.document.documentElement.dataset.docMode, 'docx')
assert.equal(window.document.getElementById('docx-header-bar').hidden, false)
assert.equal(window.document.getElementById('docx-header-text').textContent, '六级写译冲刺 · 页眉')
assert.equal(window.document.getElementById('docx-footer-bar').hidden, false)

api.setHtml(richWordHtml)
const roundtripped = api.getHtml()
assert.ok(roundtripped.includes('data-recording-font="Times New Roman, 宋体"'), 'Preserves mixed Latin/CJK font')
assert.ok(roundtripped.includes('data-docx-size="16"'), 'Preserves original font size')
assert.ok(roundtripped.includes('data-docx-color="#FFFFFF"'), 'Preserves white text on dark banner')
assert.ok(roundtripped.includes('data-docx-bg="#1E3A5F"'), 'Preserves dark banner cell background')
assert.ok(roundtripped.includes('data-docx-surface="dark"'), 'Marks dark surface for contrast protection')
assert.ok(roundtripped.includes('colspan="2"'), 'Preserves merged colspan')
assert.ok(roundtripped.includes('rowspan="2"'), 'Preserves merged rowspan')
assert.ok(roundtripped.includes('data-recording-font="楷体"'), 'Preserves KaiTi font')
assert.ok(roundtripped.includes('data-recording-font="仿宋"'), 'Preserves FangSong font')
assert.ok(!roundtripped.includes('六级写译冲刺 · 页眉'), 'Header chrome must never leak into body HTML')

// 2. Font family, font size & alignment editing commands
api.setHtml('<p>普通段落文字</p>')
select(1, 7)
assert.equal(api.setFontFamily('楷体'), true)
assert.ok(api.getHtml().includes('data-recording-font="楷体"'))
assert.equal(api.setFontSize('14'), true)
assert.ok(api.getHtml().includes('data-docx-size="14"'))
assert.ok(api.getHtml().includes('data-recording-font="楷体"'), 'Font size change keeps font family intact')
assert.equal(api.setAlign('center'), true)
assert.ok(api.getHtml().includes('data-align="center"'))

// 3. Resume caret capture & restore after background blur
api.setHtml('<p>第一行</p><p>第二行正在输入的词句</p>')
let caretPos = null
view.state.doc.descendants((node, pos) => {
  if (node.isText && node.text.includes('正在输入')) caretPos = pos + 6
})
assert.ok(caretPos !== null)
select(caretPos)
window.scrollY = 220
api.captureResumeCaret()
// Simulate OS backgrounding blur + caret reset to pos=1
view.dom.dispatchEvent(new window.FocusEvent('blur', { bubbles: false }))
window.dispatchEvent(new window.Event('blur'))
select(1)
window.scrollY = 0
assert.equal(api.restoreResumeCaret(), true)
assert.equal(view.state.selection.from, caretPos, 'Resume must restore exact caret position')
assert.equal(window.scrollY, 220, 'Resume must restore exact scroll position')

// 4. Scroll message emission for title auto-hide
messages.length = 0
const rootEl = window.document.scrollingElement || window.document.documentElement
Object.defineProperty(rootEl, 'scrollHeight', { value: 2400, configurable: true })
Object.defineProperty(window, 'innerHeight', { value: 800, configurable: true })
window.scrollY = 140
window.dispatchEvent(new window.Event('scroll'))
await new Promise(resolve => setTimeout(resolve, 40))
const scrollMsg = messages.find(m => m.type === 'scroll')
assert.ok(scrollMsg && scrollMsg.y === 140 && scrollMsg.delta > 0, `Expected scroll event, got: ${JSON.stringify(messages)}`)

console.log('PASS: Rich DOCX HTML/fonts/merged-cells/chrome, font/size/align commands, resume caret recovery & scroll events')
dom.window.close()
