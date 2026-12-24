import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { JSDOM } from 'jsdom'
import vm from 'node:vm'

const dom = new JSDOM(readFileSync(new URL('../assets/editor/index.html', import.meta.url), 'utf8'), {
  pretendToBeVisual: true,
  url: 'http://127.0.0.1',
})
const { window } = dom
window.document.documentElement.lang = 'zh-CN'

const messages = []
window.RecordingBridge = {
  postMessage(raw) {
    try { messages.push(JSON.parse(raw)) } catch {}
  },
}
window.scrollBy = () => {}
window.Range.prototype.getClientRects = () => []
window.Range.prototype.getBoundingClientRect = () => ({ top: 10, bottom: 28, left: 20, right: 100, width: 80, height: 18 })

vm.runInContext(
  readFileSync(new URL('../assets/editor/editor.js', import.meta.url), 'utf8'),
  vm.createContext(window),
)

const api = window.recordingEditor
const view = window.document.querySelector('.tiptap').editor.view
const TextSel = view.state.selection.constructor
const select = (a, b = a) =>
  view.dispatch(view.state.tr.setSelection(TextSel.create(view.state.doc, a, b)))

// 1. insertVideos embeds playable VaultVideo block, preserves attrs across HTML roundtrip & supports undo/redo
api.setHtml('<p>操作步骤说明</p>')
select(7)
const ok = api.insertVideos([
  {
    src: 'http://127.0.0.1:9999/vault/tok/assets/demo.mp4',
    vaultSrc: 'assets/demo.mp4',
    title: '无菌换药演示.mp4',
  },
])
assert.equal(ok, true, 'insertVideos should succeed')

const blockEl = window.document.querySelector('.recording-video-block')
assert.ok(blockEl, 'Video NodeView block should render in editor DOM')
const videoEl = blockEl.querySelector('video')
assert.ok(videoEl, 'Native HTML5 <video> element should exist inside block')
assert.equal(videoEl.controls, true, 'Video should expose native controls')
assert.equal(videoEl.getAttribute('data-vault-src'), 'assets/demo.mp4')
assert.equal(blockEl.querySelector('.recording-video-title')?.textContent, '无菌换药演示.mp4')

const serialized = api.getHtml()
assert.ok(serialized.includes('<video'), `Serialized HTML should contain <video>, got: ${serialized}`)
assert.ok(serialized.includes('data-vault-src="assets/demo.mp4"'))
assert.ok(serialized.includes('data-title="无菌换药演示.mp4"'))

// Reload roundtrip preserves width & title
api.setHtml(
  '<p>顶部</p><video src="http://127.0.0.1/vault/t/assets/demo.mp4" data-vault-src="assets/demo.mp4" data-title="演示视频.mp4" data-recording-width="480" controls playsinline preload="metadata"></video><p>底部</p>',
)
const reloadedBlock = window.document.querySelector('.recording-video-block')
assert.ok(reloadedBlock)
assert.equal(reloadedBlock.style.width, '480px')
assert.equal(reloadedBlock.querySelector('.recording-video-title')?.textContent, '演示视频.mp4')

// 2. External open & delete buttons emit video-open messages; removeVideo + undo restores cleanly
messages.length = 0
const btns = reloadedBlock.querySelectorAll('.recording-video-btn')
assert.equal(btns.length, 2, 'Video block should provide External Open and Delete buttons')
btns[0].click()
assert.ok(
  messages.some((m) => m.type === 'video-open' && m.action === 'external' && m.src === 'assets/demo.mp4'),
  'Clicking open button should post video-open external action',
)
messages.length = 0
btns[1].click()
const deleteMsg = messages.find((m) => m.type === 'video-open' && m.action === 'delete' && m.src === 'assets/demo.mp4')
assert.ok(deleteMsg && typeof deleteMsg.at === 'number', 'Clicking delete button should post video-open delete action with node position')

assert.equal(api.removeVideo(deleteMsg.at, 'assets/demo.mp4'), true)
assert.equal(window.document.querySelectorAll('.recording-video-block').length, 0, 'removeVideo should delete the video node')
api.undo()
assert.equal(window.document.querySelectorAll('.recording-video-block').length, 1, 'Undo should restore removed video node')

// 3. Backspace immediately after a video selects the video node instead of deleting it accidentally
let paraAfterPos = null
view.state.doc.descendants((node, pos) => {
  if (node.isTextblock && node.textContent === '底部') {
    paraAfterPos = pos + 1
  }
})
assert.ok(paraAfterPos !== null)
select(paraAfterPos)
const bkEv = new window.KeyboardEvent('keydown', { key: 'Backspace', bubbles: true, cancelable: true })
view.dom.dispatchEvent(bkEv)
assert.equal(bkEv.defaultPrevented, true, 'Backspace adjacent to video must select node instead of silently deleting')
assert.equal(window.document.querySelectorAll('.recording-video-block').length, 1)

// 4. Inserting video while cursor is inside a table places the video outside the table (no cell corruption)
api.setHtml('<table><tbody><tr><td><p>单元格</p></td></tr></tbody></table>')
let cellPos = null
view.state.doc.descendants((node, pos) => {
  if (node.isText && node.text === '单元格') cellPos = pos + 1
})
select(cellPos)
assert.equal(
  api.insertVideos([{ src: 'http://127.0.0.1/v/assets/a.mp4', vaultSrc: 'assets/a.mp4', title: 'a.mp4' }]),
  true,
)
assert.equal(window.document.querySelector('table video'), null, 'Video must never be nested inside a table cell')
assert.equal(window.document.querySelectorAll('.recording-video-block').length, 1)

// 5. Paste video file (small <=25MB -> paste-video dataUrl; large >25MB -> paste-clipboard-files; empty clipboard -> paste-clipboard-files)
class FakeFileReader {
  readAsDataURL() {
    this.result = 'data:video/mp4;base64,AAAAIGZ0eXBpc29t'
    if (typeof this.onload === 'function') this.onload()
  }
}
const origFileReader = window.FileReader
window.FileReader = FakeFileReader

// 5a. Small pasted video file
messages.length = 0
const smallPasteEv = new window.Event('paste', { bubbles: true, cancelable: true })
Object.defineProperty(smallPasteEv, 'clipboardData', {
  value: {
    items: [
      {
        kind: 'file',
        type: 'video/mp4',
        getAsFile: () => ({ name: 'clip.mp4', type: 'video/mp4', size: 1024 }),
      },
    ],
    files: [],
    getData: () => '',
  },
})
view.dom.dispatchEvent(smallPasteEv)
assert.equal(smallPasteEv.defaultPrevented, true)
assert.ok(
  messages.some((m) => m.type === 'paste-video' && m.name === 'clip.mp4' && m.dataUrl.startsWith('data:video/mp4;base64,')),
  'Small video paste should post paste-video with dataUrl',
)

// 5b. Large (>25MB) pasted video delegates to host native file clipboard (zero JS base64 OOM)
messages.length = 0
const largePasteEv = new window.Event('paste', { bubbles: true, cancelable: true })
Object.defineProperty(largePasteEv, 'clipboardData', {
  value: {
    items: [
      {
        kind: 'file',
        type: 'video/mp4',
        getAsFile: () => ({ name: 'lecture.mp4', type: 'video/mp4', size: 40 * 1024 * 1024 }),
      },
    ],
    files: [],
    getData: () => '',
  },
})
view.dom.dispatchEvent(largePasteEv)
assert.equal(largePasteEv.defaultPrevented, true)
assert.ok(
  messages.some((m) => m.type === 'paste-clipboard-files' && m.preferVideo === true && m.name === 'lecture.mp4'),
  'Large video paste must delegate to host CF_HDROP file clipboard',
)

// 5c. Empty WebView2 clipboardData on Ctrl+V triggers native CF_HDROP probe
messages.length = 0
const emptyPasteEv = new window.Event('paste', { bubbles: true, cancelable: true })
Object.defineProperty(emptyPasteEv, 'clipboardData', {
  value: {
    items: [],
    files: [],
    getData: () => '',
  },
})
view.dom.dispatchEvent(emptyPasteEv)
assert.ok(
  messages.some((m) => m.type === 'paste-clipboard-files'),
  'Empty clipboardData paste should ask host to inspect Windows CF_HDROP files',
)

// 5d. Dropping a video file prevents browser navigation and forwards video to host
messages.length = 0
const dropEv = new window.Event('drop', { bubbles: true, cancelable: true })
Object.defineProperty(dropEv, 'dataTransfer', {
  value: {
    files: [{ name: 'dropped.webm', type: 'video/webm', size: 2048 }],
  },
})
view.dom.dispatchEvent(dropEv)
assert.equal(dropEv.defaultPrevented, true)
assert.ok(
  messages.some((m) => m.type === 'paste-video' && m.name === 'dropped.webm'),
  'Dropping video file should forward paste-video to host',
)

window.FileReader = origFileReader

// 6. index.html sync & CSS presence
const srcHtml = readFileSync(new URL('./index.html', import.meta.url), 'utf8')
const assetHtml = readFileSync(new URL('../assets/editor/index.html', import.meta.url), 'utf8')
assert.equal(assetHtml, srcHtml, 'assets/editor/index.html must match editor_web/index.html byte-for-byte')
assert.ok(srcHtml.includes('.recording-video-block'), 'index.html must style .recording-video-block')

console.log('PASS: PN-BUG-039 embedded video block, HTML roundtrip, resize/delete/undo, table safety, paste-video & CF_HDROP delegation')
dom.window.close()
