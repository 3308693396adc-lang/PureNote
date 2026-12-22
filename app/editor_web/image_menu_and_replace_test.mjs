import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { JSDOM } from 'jsdom'
import vm from 'node:vm'

const dom = new JSDOM('<!DOCTYPE html><html lang="zh-CN"><body><div id="editor"></div></body></html>', {
  pretendToBeVisual: true,
  url: 'http://127.0.0.1',
})
const { window } = dom
Object.defineProperty(window, 'innerWidth', { value: 960, configurable: true })
Object.defineProperty(window, 'innerHeight', { value: 640, configurable: true })

const events = []
window.RecordingBridge = { postMessage: (raw) => events.push(JSON.parse(raw)) }
window.Range.prototype.getClientRects = () => []
window.Range.prototype.getBoundingClientRect = () => ({ top: 0, bottom: 0, left: 0, right: 0, width: 0, height: 0 })

vm.runInContext(
  readFileSync(new URL('../assets/editor/editor.js', import.meta.url), 'utf8'),
  vm.createContext(window),
)

const api = window.recordingEditor
const view = window.document.querySelector('.tiptap').editor.view

api.setHtml(
  '<p>前置笔记内容</p><img src="http://127.0.0.1/table.png" data-vault-src="assets/table.png"><img src="http://127.0.0.1/keep.png" data-vault-src="assets/keep.png"><p>后置笔记内容</p>',
)

const blocks = window.document.querySelectorAll('.recording-image-block')
assert.equal(blocks.length, 2)
const firstBlock = blocks[0]
const firstImg = firstBlock.querySelector('img')
const menuBtn = firstBlock.querySelector('.recording-image-menu')
const recognizeBtn = firstBlock.querySelector('.recording-image-recognize')
assert.ok(menuBtn, 'top-right image action menu trigger should exist')
assert.ok(recognizeBtn, 'top-right quick recognize trigger should exist')
assert.equal(menuBtn.title, '图片操作')

// Mock trigger rect near upper-right of the image block.
menuBtn.getBoundingClientRect = () => ({
  top: 120,
  bottom: 148,
  left: 620,
  right: 648,
  width: 28,
  height: 28,
})

// 1. Clicking the top-right menu opens an in-place anchored popover right below the trigger (never at screen bottom).
firstImg.click()
assert.ok(firstBlock.classList.contains('recording-image-selected'))
menuBtn.click()

const popover = window.document.getElementById('recording-image-popover')
assert.ok(popover, 'in-place image action popover should be created')
assert.equal(popover.hidden, false)
const popTop = parseInt(popover.style.top, 10)
const popLeft = parseInt(popover.style.left, 10)
assert.ok(popTop >= 148 && popTop <= 170, `popover top (${popTop}) should sit directly under the trigger button`)
assert.ok(popLeft >= 10 && popLeft <= 648, `popover left (${popLeft}) should stay inside viewport`)
assert.equal(events.at(-1).type, 'image-open')
assert.equal(events.at(-1).action, 'menu')
assert.equal(events.at(-1).src, 'assets/table.png')

const items = Array.from(popover.querySelectorAll('.recording-image-popover-item'))
assert.deepEqual(
  items.map((el) => el.dataset.action),
  ['recognize', 'view', 'ai', 'copy', 'delete'],
)
assert.equal(items[0].textContent.trim(), '识别为文字/表格')
assert.equal(items[3].textContent.trim(), '复制图片')
assert.equal(items[4].textContent.trim(), '删除图片')

// 2. Clicking a menu item closes the popover and sends the exact action to Flutter.
popover.querySelector('[data-action="copy"]').click()
assert.equal(popover.hidden, true)
assert.equal(events.at(-1).type, 'image-open')
assert.equal(events.at(-1).action, 'copy')
assert.equal(events.at(-1).src, 'assets/table.png')

// 3. Context menu opens the same anchored popover near pointer and flips upward if near bottom edge.
firstImg.dispatchEvent(
  new window.MouseEvent('contextmenu', {
    bubbles: true,
    cancelable: true,
    clientX: 920,
    clientY: 610,
  }),
)
assert.equal(popover.hidden, false)
const flippedTop = parseInt(popover.style.top, 10)
const clampedLeft = parseInt(popover.style.left, 10)
assert.ok(flippedTop < 610, `popover near bottom edge should flip upward (got ${flippedTop})`)
assert.ok(clampedLeft <= 960 - 10, `popover near right edge should stay inside viewport (got ${clampedLeft})`)

// Escape dismisses the popover cleanly.
window.document.dispatchEvent(new window.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
assert.equal(popover.hidden, true)

// 4. Quick recognize button triggers action: 'recognize' directly.
recognizeBtn.click()
assert.equal(events.at(-1).type, 'image-open')
assert.equal(events.at(-1).action, 'recognize')
assert.equal(events.at(-1).src, 'assets/table.png')

// 5. replaceImageWithHtml atomically replaces the target image with heading + text + table and supports single-step undo/redo.
const imagePositions = []
view.state.doc.descendants((node, pos) => {
  if (node.type.name === 'image') imagePositions.push({ pos, src: node.attrs.vaultSrc })
})
assert.equal(imagePositions.length, 2)
const targetAt = imagePositions[0].pos

const recognizedHtml =
  '<h2>六、左心衰与右心衰的区别</h2>' +
  '<p>这部分需要你能够闭卷复述。</p>' +
  '<table><tbody>' +
  '<tr><th><p>对比项目</p></th><th><p>左心衰</p></th><th><p>右心衰</p></th></tr>' +
  '<tr><td><p>主要病理改变</p></td><td><p>肺循环淤血</p></td><td><p>体循环淤血</p></td></tr>' +
  '<tr><td><p>突出表现</p></td><td><p>呼吸困难</p></td><td><p>身体低垂部位水肿</p></td></tr>' +
  '</tbody></table>'

// Guard checks refuse mismatched vaultSrc or empty html.
assert.equal(api.replaceImageWithHtml(targetAt, 'assets/wrong.png', recognizedHtml), false)
assert.equal(api.replaceImageWithHtml(targetAt, 'assets/table.png', '   '), false)

const beforeReplaceHtml = api.getHtml()
assert.equal(api.replaceImageWithHtml(targetAt, 'assets/table.png', recognizedHtml), true)
const afterReplaceHtml = api.getHtml()
assert.ok(!afterReplaceHtml.includes('assets/table.png'), 'replaced image should be removed')
assert.ok(afterReplaceHtml.includes('assets/keep.png'), 'other images must remain intact')
assert.ok(afterReplaceHtml.includes('前置笔记内容'))
assert.ok(afterReplaceHtml.includes('后置笔记内容'))
assert.ok(afterReplaceHtml.includes('<h2>六、左心衰与右心衰的区别</h2>'))
assert.ok(afterReplaceHtml.includes('<table'))
assert.ok(afterReplaceHtml.includes('肺循环淤血'))
assert.ok(afterReplaceHtml.includes('身体低垂部位水肿'))
assert.equal(window.document.querySelectorAll('img').length, 1)

// Single undo restores the original image completely; redo reapplies the table & text.
api.undo()
assert.equal(api.getHtml(), beforeReplaceHtml)
assert.equal(window.document.querySelectorAll('img').length, 2)
api.redo()
assert.equal(api.getHtml(), afterReplaceHtml)
assert.equal(window.document.querySelectorAll('img').length, 1)

// 6. insertHtmlAfterImage retains the image and inserts recognized text below it.
const remainingPositions = []
view.state.doc.descendants((node, pos) => {
  if (node.type.name === 'image') remainingPositions.push({ pos, src: node.attrs.vaultSrc })
})
assert.equal(remainingPositions.length, 1)
assert.equal(
  api.insertHtmlAfterImage(remainingPositions[0].pos, 'assets/keep.png', '<p>图片下方补充识别文字</p>'),
  true,
)
const afterInsertHtml = api.getHtml()
assert.ok(afterInsertHtml.includes('assets/keep.png'))
assert.ok(afterInsertHtml.includes('图片下方补充识别文字'))
api.undo()
assert.ok(!api.getHtml().includes('图片下方补充识别文字'))
assert.ok(api.getHtml().includes('assets/keep.png'))

console.log('PASS: PN-BUG-027 anchored image action popover, quick recognize, atomic replaceImageWithHtml & insertHtmlAfterImage with undo/redo')
dom.window.close()
