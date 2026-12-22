import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { JSDOM } from 'jsdom'
import vm from 'node:vm'

const dom = new JSDOM('<!DOCTYPE html><html lang="zh-CN"><body><div id="editor"></div></body></html>', {
  pretendToBeVisual: true,
  url: 'http://127.0.0.1',
})
const { window } = dom
Object.defineProperty(window, 'innerWidth', { value: 1080, configurable: true })
Object.defineProperty(window, 'innerHeight', { value: 720, configurable: true })

const events = []
window.RecordingBridge = { postMessage: (raw) => events.push(JSON.parse(raw)) }
window.Range.prototype.getClientRects = () => []
window.Range.prototype.getBoundingClientRect = () => ({ top: 0, bottom: 0, left: 0, right: 0, width: 0, height: 0 })

vm.runInContext(
  readFileSync(new URL('../assets/editor/editor.js', import.meta.url), 'utf8'),
  vm.createContext(window),
)

const api = window.recordingEditor
const editor = window.document.querySelector('.tiptap').editor
const latestState = () => [...events].reverse().find((e) => e.type === 'state')

// 1. Multi-step font size for ordinary Markdown notes (data-recording-size + undo/redo + validation)
api.setHtml('<p>护理学重点总结</p>')
editor.commands.setTextSelection({ from: 1, to: 8 })
assert.equal(api.setFontSize('24'), true)
assert.equal(latestState().fontSize, '24')
const html24 = api.getHtml()
assert.ok(html24.includes('data-recording-size="24"'), 'HTML should emit data-recording-size="24"')
assert.ok(/font-size:\s*24pt/.test(html24), 'HTML should emit inline font-size:24pt')

// Fractional Chinese preset (10.5pt 五号) and large display preset (48pt)
assert.equal(api.setFontSize('10.5'), true)
assert.equal(latestState().fontSize, '10.5')
assert.ok(api.getHtml().includes('data-recording-size="10.5"'))

assert.equal(api.setFontSize('48'), true)
assert.equal(latestState().fontSize, '48')
assert.ok(api.getHtml().includes('data-recording-size="48"'))

// Single-step undo reverts 48pt -> 10.5pt and redo restores 48pt
api.undo()
assert.ok(api.getHtml().includes('data-recording-size="10.5"'))
api.redo()
assert.ok(api.getHtml().includes('data-recording-size="48"'))

// Clearing font size removes the mark cleanly; out-of-range values are rejected
assert.equal(api.setFontSize(null), true)
assert.equal(api.getHtml().includes('data-recording-size'), false)
assert.equal(api.setFontSize('2'), false)
assert.equal(api.setFontSize('200'), false)
assert.equal(api.setFontSize('invalid'), false)

// Reloading plain note HTML with only data-recording-size restores fontSize state
api.setHtml('<p><span data-recording-size="26" style="font-size:26pt">一号重点</span></p>')
editor.commands.setTextSelection({ from: 2, to: 4 })
assert.equal(latestState().fontSize, '26')

// 2. Five table styles: modern (default), minimal, academic, striped, tinted
const sampleTableHtml =
  '<table><tbody>' +
  '<tr><th><p>项目</p></th><th><p>左心衰</p></th><th><p>右心衰</p></th></tr>' +
  '<tr><td><p>主要改变</p></td><td><p>肺循环淤血</p></td><td><p>体循环淤血</p></td></tr>' +
  '</tbody></table>'

api.setHtml(sampleTableHtml)
// Move cursor inside first header cell
let firstCellTextPos = null
editor.state.doc.descendants((node, pos) => {
  if (firstCellTextPos === null && node.isText && node.text === '项目') {
    firstCellTextPos = pos + 1
  }
})
assert.notEqual(firstCellTextPos, null)
editor.commands.setTextSelection(firstCellTextPos)
assert.equal(latestState().inTable, true)
assert.equal(latestState().tableStyle, 'modern')

for (const style of ['minimal', 'academic', 'striped', 'tinted']) {
  assert.equal(api.setTableStyle(style), true, `setTableStyle(${style}) should succeed`)
  assert.equal(latestState().tableStyle, style)
  assert.ok(
    api.getHtml().includes(`data-table-style="${style}"`),
    `HTML should persist data-table-style="${style}"`,
  )
}

// Undo/redo table style transitions cleanly
api.undo()
assert.ok(api.getHtml().includes('data-table-style="striped"'))
api.redo()
assert.ok(api.getHtml().includes('data-table-style="tinted"'))

// Resetting back to default 'modern' keeps clean <table> without redundant attribute
assert.equal(api.setTableStyle('modern'), true)
assert.equal(latestState().tableStyle, 'modern')
assert.equal(api.getHtml().includes('data-table-style='), false)

// Invalid style names are rejected without corrupting table
assert.equal(api.setTableStyle('unknown-style'), false)
assert.equal(api.setTableStyle(''), false)

// Reloading HTML with persisted data-table-style restores state().tableStyle
api.setHtml(sampleTableHtml.replace('<table>', '<table data-table-style="academic">'))
let reloadPos = null
editor.state.doc.descendants((node, pos) => {
  if (reloadPos === null && node.isText && node.text === '项目') reloadPos = pos + 1
})
editor.commands.setTextSelection(reloadPos)
assert.equal(latestState().tableStyle, 'academic')
assert.ok(api.getHtml().includes('data-table-style="academic"'))

// 3. Bundled assets/editor/index.html stays synced with source and contains all 5 style rules
const srcIndex = readFileSync(new URL('./index.html', import.meta.url), 'utf8')
const assetIndex = readFileSync(new URL('../assets/editor/index.html', import.meta.url), 'utf8')
assert.equal(assetIndex, srcIndex, 'assets/editor/index.html must match editor_web/index.html')
for (const style of ['minimal', 'academic', 'striped', 'tinted']) {
  assert.ok(
    assetIndex.includes(`data-table-style="${style}"`),
    `CSS must define style rule for ${style}`,
  )
}

console.log('PASS: PN-BUG-028 multi-step font sizes and 5 table styles with undo/redo & HTML persistence')
