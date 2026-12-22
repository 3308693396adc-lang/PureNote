import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { JSDOM } from 'jsdom'
import vm from 'node:vm'

const indexHtml = readFileSync(new URL('./index.html', import.meta.url), 'utf8')
const editorBundle = readFileSync(new URL('../assets/editor/editor.js', import.meta.url), 'utf8')

function createEditorSim({
  contentHeight = 4000,
  viewportWidth = 900,
  viewportHeight = 760,
  blockHeight = 80,
} = {}) {
  const dom = new JSDOM(indexHtml, {
    pretendToBeVisual: true,
    url: 'http://127.0.0.1/?theme=light',
  })
  const { window } = dom
  let curContentH = contentHeight
  let curVw = viewportWidth
  let curVh = viewportHeight
  let curBlockH = blockHeight
  let scrollY = 0
  const messages = []
  const resizeCallbacks = new Set()

  window.RecordingBridge = {
    postMessage(raw) {
      try {
        messages.push(JSON.parse(raw))
      } catch {}
    },
  }
  window.Range.prototype.getClientRects = () => []
  window.Range.prototype.getBoundingClientRect = () => ({ top: 0, bottom: 0, left: 0, right: 0, width: 0, height: 0 })

  class FakeResizeObserver {
    constructor(cb) { this.cb = cb }
    observe() { resizeCallbacks.add(this.cb) }
    disconnect() { resizeCallbacks.delete(this.cb) }
  }
  window.ResizeObserver = FakeResizeObserver

  const root = window.document.scrollingElement || window.document.documentElement
  const editorEl = window.document.getElementById('editor')
  Object.defineProperty(root, 'scrollHeight', { get: () => curContentH, configurable: true })
  Object.defineProperty(root, 'clientHeight', { get: () => curVh, configurable: true })
  Object.defineProperty(root, 'clientWidth', { get: () => curVw, configurable: true })
  Object.defineProperty(window.document.body, 'scrollHeight', { get: () => curContentH, configurable: true })
  Object.defineProperty(editorEl, 'scrollHeight', { get: () => curContentH, configurable: true })
  Object.defineProperty(window, 'innerHeight', { get: () => curVh, configurable: true })
  Object.defineProperty(window, 'innerWidth', { get: () => curVw, configurable: true })

  function maxScroll() {
    return Math.max(0, curContentH - curVh)
  }
  function clampScroll(next) {
    return Math.max(0, Math.min(maxScroll(), Math.round(next)))
  }

  Object.defineProperty(window, 'scrollY', {
    get: () => scrollY,
    set: (v) => { scrollY = clampScroll(v) },
    configurable: true,
  })
  Object.defineProperty(root, 'scrollTop', {
    get: () => scrollY,
    set: (v) => { scrollY = clampScroll(v) },
    configurable: true,
  })
  Object.defineProperty(window.document.body, 'scrollTop', {
    get: () => scrollY,
    set: (v) => { scrollY = clampScroll(v) },
    configurable: true,
  })
  window.scrollTo = (optsOrX, y) => {
    const top = typeof optsOrX === 'object' && optsOrX !== null ? (optsOrX.top ?? 0) : (y ?? 0)
    const next = clampScroll(top)
    if (next !== scrollY) {
      scrollY = next
      window.dispatchEvent(new window.Event('scroll'))
    }
  }

  vm.runInContext(editorBundle, vm.createContext(window))
  const api = window.recordingEditor
  const pm = window.document.querySelector('.ProseMirror')

  function attachBlockGeometry() {
    const children = Array.from(pm.children)
    children.forEach((el, idx) => {
      el.getBoundingClientRect = () => {
        const top = idx * curBlockH - scrollY
        return {
          top,
          bottom: top + curBlockH,
          left: 0,
          right: curVw,
          width: curVw,
          height: curBlockH,
        }
      }
    })
  }

  function setContentHeight(nextH, { notifyResizeObserver = true, nextBlockHeight } = {}) {
    curContentH = nextH
    if (typeof nextBlockHeight === 'number') curBlockH = nextBlockHeight
    scrollY = clampScroll(scrollY)
    attachBlockGeometry()
    if (notifyResizeObserver) {
      for (const cb of resizeCallbacks) cb([])
    }
  }

  function setViewportWidth(nextW) {
    curVw = nextW
  }

  function userScrollTo(y) {
    scrollY = clampScroll(y)
    window.dispatchEvent(new window.Event('scroll'))
  }

  return {
    window,
    api,
    pm,
    messages,
    attachBlockGeometry,
    setContentHeight,
    setViewportWidth,
    userScrollTo,
    getScrollY: () => scrollY,
    getMaxScroll: () => maxScroll(),
  }
}

const longHtml = Array.from(
  { length: 50 },
  (_, i) => `<p>第 ${i + 1} 段唯一标记内容 BlockMarker_${String(i + 1).padStart(2, '0')} 用于验证退出位置恢复。</p>`,
).join('')

// 1. Capture exit position at middle of long note & restore accurately on reopen
{
  const sim = createEditorSim({ contentHeight: 4000, viewportWidth: 900, viewportHeight: 760, blockHeight: 80 })
  sim.api.setHtml(longHtml)
  sim.attachBlockGeometry()
  sim.userScrollTo(2120)
  assert.equal(sim.getScrollY(), 2120)

  const saved = sim.api.captureReadingPosition()
  assert.equal(saved.scrollY, 2120)
  assert.equal(saved.atBottom, false)
  assert.equal(saved.anchorIndex, 26, '2120 / 80 = block 26 at top of viewport')
  assert.ok(saved.anchorText.includes('BlockMarker_27'), `Expected anchor text for block 27, got ${saved.anchorText}`)
  assert.ok(saved.anchorOffsetRatio > 0.45 && saved.anchorOffsetRatio < 0.55)
  sim.window.close()

  const reopened = createEditorSim({ contentHeight: 4000, viewportWidth: 900, viewportHeight: 760, blockHeight: 80 })
  reopened.api.setHtml(longHtml, saved)
  reopened.attachBlockGeometry()
  assert.equal(reopened.getScrollY(), 2120, 'Reopened note must immediately land at saved scrollY=2120')
  reopened.window.close()
}

// 2. Exit at bottom + reopen with async image growth keeps landing at true bottom
{
  const htmlWithImages = `${longHtml}<p><img src="http://127.0.0.1/img1.png" data-vault-src="assets/1.png"></p><p>最末尾一段结论</p>`
  const exitSim = createEditorSim({ contentHeight: 4800, viewportWidth: 412, viewportHeight: 760 })
  exitSim.api.setHtml(htmlWithImages)
  exitSim.userScrollTo(4040)
  const saved = exitSim.api.captureReadingPosition()
  assert.equal(saved.atBottom, true)
  exitSim.window.close()

  // On reopen, images haven't loaded yet so initial contentHeight is only 1600 (maxScroll=840)
  const reopen = createEditorSim({ contentHeight: 1600, viewportWidth: 412, viewportHeight: 760 })
  reopen.messages.length = 0
  reopen.api.setHtml(htmlWithImages, saved)
  const img = reopen.window.document.querySelector('#editor img')
  assert.ok(img)
  Object.defineProperty(img, 'complete', { value: false, configurable: true })
  // Re-arm with pending image present
  reopen.api.restoreReadingPosition(saved)
  assert.equal(reopen.getScrollY(), 840, 'Initially clamped to pre-image bottom')

  // Initial restore lock must NOT leak premature reading-position overwrites
  const prematurePos = reopen.messages.filter(m => m.type === 'reading-position')
  assert.equal(prematurePos.length, 0, 'Must not overwrite saved position before initial restore settles')

  // Image finishes loading and expands document to 4800px
  Object.defineProperty(img, 'complete', { value: true, configurable: true })
  reopen.setContentHeight(4800, { notifyResizeObserver: true })
  img.dispatchEvent(new reopen.window.Event('load'))
  assert.equal(reopen.getScrollY(), 4040, 'Must follow document growth to exact bottom 4040 once image loads')
  reopen.window.close()
}

// 3. Cross-screen width change (desktop 900px -> phone 390px) uses paragraph anchor accurately
{
  const desktop = createEditorSim({ contentHeight: 4000, viewportWidth: 900, viewportHeight: 760, blockHeight: 80 })
  desktop.api.setHtml(longHtml)
  desktop.attachBlockGeometry()
  // Block index 20 (BlockMarker_21) sits at 20 * 80 = 1600
  desktop.userScrollTo(1620)
  const saved = desktop.api.captureReadingPosition()
  assert.equal(saved.anchorIndex, 20)
  assert.ok(saved.anchorText.includes('BlockMarker_21'))
  desktop.window.close()

  // Narrow mobile screen wraps text taller: each block is 140px (total 7000px)
  // Block 20 now starts at 20 * 140 = 2800, + 0.25 * 140 = 2835
  const mobile = createEditorSim({ contentHeight: 7000, viewportWidth: 390, viewportHeight: 760, blockHeight: 140 })
  mobile.api.setHtml(longHtml)
  mobile.attachBlockGeometry()
  mobile.api.restoreReadingPosition(saved)
  assert.ok(
    Math.abs(mobile.getScrollY() - 2835) <= 4,
    `Expected mobile anchor restore near 2835, got ${mobile.getScrollY()}`,
  )
  mobile.window.close()
}

// 4. User interaction (wheel / touch / scrollToEdge) immediately cancels initial restore lock
{
  const sim = createEditorSim({ contentHeight: 1800, viewportWidth: 900, viewportHeight: 760 })
  sim.api.setHtml(longHtml, { scrollY: 3200, maxScrollY: 3600, ratio: 0.88, atBottom: false, viewportWidth: 900 })
  assert.equal(sim.getScrollY(), 1040)

  // User manually wheels up to top 120px
  sim.window.dispatchEvent(new sim.window.Event('wheel'))
  sim.userScrollTo(120)
  assert.equal(sim.getScrollY(), 120)

  // Document finishes growing later: must NOT yank user back down
  sim.setContentHeight(4400, { notifyResizeObserver: true })
  assert.equal(sim.getScrollY(), 120, 'User manual scroll must immediately release initial restore lock')

  // Clicking top button resets position to 0 and immediately emits reading-position
  sim.messages.length = 0
  assert.equal(sim.api.scrollToEdge('top'), true)
  assert.equal(sim.getScrollY(), 0)
  const topPos = sim.messages.find(m => m.type === 'reading-position')
  assert.ok(topPos && topPos.position.scrollY === 0 && topPos.position.atBottom === false)
  sim.window.close()
}

// 5. Scrolling back to 0 explicitly saves top so next open stays at top
{
  const sim = createEditorSim({ contentHeight: 4000, viewportWidth: 900, viewportHeight: 760 })
  sim.api.setHtml(longHtml)
  sim.userScrollTo(2400)
  sim.userScrollTo(0)
  const savedTop = sim.api.captureReadingPosition()
  assert.equal(savedTop.scrollY, 0)
  assert.equal(savedTop.atBottom, false)
  assert.equal(savedTop.ratio, 0)

  sim.api.setHtml(longHtml, savedTop)
  assert.equal(sim.getScrollY(), 0)
  sim.window.close()
}

console.log('PASS: PN-BUG-006 reading position capture, anchor/ratio/bottom restore, async image growth, user cancellation & top reset')
