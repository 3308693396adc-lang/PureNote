import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { JSDOM } from 'jsdom'
import vm from 'node:vm'

const indexHtml = readFileSync(new URL('./index.html', import.meta.url), 'utf8')
const editorBundle = readFileSync(new URL('../assets/editor/editor.js', import.meta.url), 'utf8')

function createAndroidWebViewSim({ contentHeight = 2000, fullHeight = 750, imeHeight = 350 } = {}) {
  const dom = new JSDOM(indexHtml, {
    pretendToBeVisual: true,
    url: 'http://127.0.0.1/?theme=light',
    userAgent: 'Mozilla/5.0 (Linux; Android 15; Pixel 9) AppleWebKit/537.36 Chrome/131.0.0.0 Mobile Safari/537.36',
  })
  const { window } = dom
  let viewportH = fullHeight - imeHeight
  let visualH = viewportH
  let scrollY = 0
  let nonPreventScrollFocusCalls = 0
  let anyFocusCalls = 0
  const messages = []
  const vvListeners = new Set()

  window.RecordingBridge = {
    postMessage(raw) {
      try {
        messages.push(JSON.parse(raw))
      } catch {}
    },
  }
  window.Range.prototype.getClientRects = () => []
  window.Range.prototype.getBoundingClientRect = () => ({ top: 0, bottom: 0, left: 0, right: 0, width: 0, height: 0 })

  const root = window.document.scrollingElement || window.document.documentElement
  Object.defineProperty(root, 'scrollHeight', { get: () => contentHeight, configurable: true })
  Object.defineProperty(root, 'clientHeight', { get: () => viewportH, configurable: true })
  Object.defineProperty(window.document.body, 'scrollHeight', { get: () => contentHeight, configurable: true })
  Object.defineProperty(window, 'innerHeight', { get: () => viewportH, configurable: true })
  Object.defineProperty(window, 'visualViewport', {
    value: {
      get height() { return visualH },
      addEventListener(type, fn) { if (type === 'resize') vvListeners.add(fn) },
      removeEventListener(type, fn) { if (type === 'resize') vvListeners.delete(fn) },
    },
    configurable: true,
  })

  function maxScroll() {
    return Math.max(0, contentHeight - viewportH)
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
  const view = window.document.querySelector('.tiptap').editor.view
  const origFocus = view.dom.focus.bind(view.dom)
  view.dom.focus = function (opts) {
    anyFocusCalls++
    if (!opts || opts.preventScroll !== true) {
      nonPreventScrollFocusCalls++
    }
    return origFocus(opts)
  }

  const select = (a, b = a) =>
    view.dispatch(view.state.tr.setSelection(view.state.selection.constructor.create(view.state.doc, a, b)))

  function setViewportHeight(nextH, { fireScrollFirst = false } = {}) {
    viewportH = nextH
    visualH = nextH
    const clamped = clampScroll(scrollY)
    const changed = clamped !== scrollY
    scrollY = clamped
    if (fireScrollFirst) {
      if (changed) window.dispatchEvent(new window.Event('scroll'))
      window.dispatchEvent(new window.Event('resize'))
      for (const fn of vvListeners) fn(new window.Event('resize'))
    } else {
      window.dispatchEvent(new window.Event('resize'))
      for (const fn of vvListeners) fn(new window.Event('resize'))
      if (changed) window.dispatchEvent(new window.Event('scroll'))
    }
  }

  function userScrollTo(y) {
    scrollY = clampScroll(y)
    window.dispatchEvent(new window.Event('scroll'))
  }

  function simulateNativeDrift(y) {
    scrollY = clampScroll(y)
    window.dispatchEvent(new window.Event('scroll'))
  }

  function locateTextEnd(needle) {
    let posFound = null
    view.state.doc.descendants((node, pos) => {
      if (node.isText && node.text.includes(needle)) {
        posFound = pos + node.text.length
      }
    })
    return posFound
  }

  return {
    dom,
    window,
    api,
    view,
    messages,
    select,
    locateTextEnd,
    setViewportHeight,
    userScrollTo,
    simulateNativeDrift,
    getScrollY: () => scrollY,
    getNonPreventScrollFocusCalls: () => nonPreventScrollFocusCalls,
    getAnyFocusCalls: () => anyFocusCalls,
    resetFocusCounters() {
      nonPreventScrollFocusCalls = 0
      anyFocusCalls = 0
    },
  }
}

// 1. Gesture app switch: IME hides and clamps scroll BEFORE captureResumeCaret(); resume restores exact bottom scroll & caret
{
  const sim = createAndroidWebViewSim({ contentHeight: 2000, fullHeight: 750, imeHeight: 350 })
  sim.api.setHtml('<p>第一段</p><p>This craft dates back to</p>')
  const endPos = sim.locateTextEnd('This craft dates back to')
  assert.ok(endPos !== null)
  sim.select(endPos)
  sim.userScrollTo(1600)
  assert.equal(sim.getScrollY(), 1600)

  // IME hides first (scroll fires before resize, simulating Chromium clamp order)
  sim.setViewportHeight(750, { fireScrollFirst: true })
  assert.equal(sim.getScrollY(), 1250)

  // Lifecycle inactive captures caret AFTER clamp already happened
  sim.api.captureResumeCaret()

  // Simulate background blur + OS reset of selection
  sim.view.dom.dispatchEvent(new sim.window.FocusEvent('blur', { bubbles: false }))
  sim.window.dispatchEvent(new sim.window.Event('blur'))
  sim.select(1)

  // Resume: prepare viewport lock, restore caret before IME finishes opening, then IME opens
  sim.api.prepareResumeViewport()
  sim.resetFocusCounters()
  assert.equal(sim.api.restoreResumeCaret(), true)
  sim.setViewportHeight(560)
  sim.api.syncResumeViewport()
  sim.setViewportHeight(400)
  sim.api.syncResumeViewport()
  await new Promise(r => setTimeout(r, 40))

  assert.equal(sim.view.state.selection.from, endPos, 'Exact caret position must survive background/resume')
  assert.equal(sim.getScrollY(), 1600, 'Bottom scrollY must return to 1600 without shifting upward')
  assert.equal(sim.getNonPreventScrollFocusCalls(), 0, 'restoreResumeCaret must never trigger non-preventScroll DOM focus')
  sim.dom.window.close()
}

// 2. 120Hz smooth IME animation: small 12px frame steps during hide and reopen keep zero drift
{
  const sim = createAndroidWebViewSim({ contentHeight: 2200, fullHeight: 760, imeHeight: 360 })
  sim.api.setHtml('<p>历史内容</p><p>最底部正在编辑的句子</p>')
  const endPos = sim.locateTextEnd('最底部正在编辑的句子')
  sim.select(endPos)
  sim.userScrollTo(1800)
  assert.equal(sim.getScrollY(), 1800)

  // 30 frames of +12px IME hide animation (400 -> 760)
  for (let h = 412; h <= 760; h += 12) {
    sim.setViewportHeight(h)
  }
  assert.equal(sim.getScrollY(), 1440)
  sim.api.captureResumeCaret()

  // Resume and 30 frames of -12px IME show animation (760 -> 400)
  sim.api.restoreResumeCaret()
  for (let h = 748; h >= 400; h -= 12) {
    sim.setViewportHeight(h)
  }
  await new Promise(r => setTimeout(r, 40))

  assert.equal(sim.getScrollY(), 1800, '120Hz incremental IME animations must restore exact 1800px scrollY')
  assert.equal(sim.view.state.selection.from, endPos)
  sim.dom.window.close()
}

// 3. captureResumeCaret BEFORE IME hides, restoreResumeCaret BEFORE IME pops back, plus WebView native focus drift
{
  const sim = createAndroidWebViewSim({ contentHeight: 2000, fullHeight: 750, imeHeight: 350 })
  sim.api.setHtml('<p>上文</p><p>结尾输入中</p>')
  const endPos = sim.locateTextEnd('结尾输入中')
  sim.select(endPos)
  sim.userScrollTo(1600)

  // Capture while keyboard is still open
  sim.api.captureResumeCaret()
  sim.setViewportHeight(750)
  assert.equal(sim.getScrollY(), 1250)

  // Resume calls restoreResumeCaret while viewport is still 750
  sim.api.restoreResumeCaret()
  assert.equal(sim.getScrollY(), 1250)
  // Keyboard pops open to 400
  sim.setViewportHeight(400)
  assert.equal(sim.getScrollY(), 1600)

  // Simulate Android WebView requestFocus()/BringIntoView asynchronously drifting scrollY to 1120
  sim.simulateNativeDrift(1120)
  sim.window.dispatchEvent(new sim.window.Event('focus'))
  await new Promise(r => setTimeout(r, 40))

  assert.equal(sim.getScrollY(), 1600, 'Native WebView focus drift during resume guard must be corrected back to 1600')
  sim.dom.window.close()
}

// 4. User manual touch/scroll immediately cancels resume lock and is NEVER snapped back
{
  const sim = createAndroidWebViewSim({ contentHeight: 2000, fullHeight: 750, imeHeight: 350 })
  sim.api.setHtml('<p>段落</p><p>末尾</p>')
  sim.userScrollTo(1600)
  sim.api.captureResumeCaret()
  sim.setViewportHeight(750)
  sim.api.restoreResumeCaret()
  sim.setViewportHeight(400)
  assert.equal(sim.getScrollY(), 1600)

  // User touches screen and scrolls up to 820
  sim.window.dispatchEvent(new sim.window.Event('touchstart'))
  sim.userScrollTo(820)
  assert.equal(sim.api.syncResumeViewport(), false, 'User interaction must release resume scroll lock')
  assert.equal(sim.getScrollY(), 820, 'User manual scroll must never be snapped back')
  sim.dom.window.close()
}

// 5. Passive clamp during IME collapse must NOT emit misleading scroll-to-top title-expand messages
{
  const sim = createAndroidWebViewSim({ contentHeight: 750, fullHeight: 750, imeHeight: 350 })
  sim.api.setHtml('<p>中等长度文档</p>')
  sim.userScrollTo(350)
  await new Promise(r => setTimeout(r, 30))
  sim.messages.length = 0

  // IME collapses -> maxScrollTop becomes 0 -> Chromium clamps scrollY from 350 to 0
  sim.setViewportHeight(750, { fireScrollFirst: true })
  await new Promise(r => setTimeout(r, 40))
  const topResetScroll = sim.messages.find(m => m.type === 'scroll' && m.y <= 6)
  assert.equal(topResetScroll, undefined, 'Passive clamp from IME hide must not emit scroll-to-top title expand event')
  sim.dom.window.close()
}

// 6. Reading-only (no IME) captureResumeScroll & restoreResumeScroll preserves scroll without focusing or opening IME
{
  const sim = createAndroidWebViewSim({ contentHeight: 2000, fullHeight: 750, imeHeight: 0 })
  sim.api.setHtml('<p>阅读模式长文档</p>')
  sim.userScrollTo(980)
  sim.api.captureResumeScroll()

  sim.messages.length = 0
  sim.resetFocusCounters()
  // Simulate OS/WebView resetting scrollTop to 0 while backgrounded
  sim.simulateNativeDrift(0)
  assert.equal(sim.getScrollY(), 0)

  assert.equal(sim.api.restoreResumeScroll(), true)
  assert.equal(sim.getScrollY(), 980, 'Reading-only resume must restore exact scroll position')
  assert.equal(sim.getAnyFocusCalls(), 0, 'Reading-only resume must never call DOM focus')
  assert.equal(
    sim.messages.some(m => m.type === 'focus-change' && m.focused === true),
    false,
    'Reading-only resume must never emit focus-change=true',
  )
  sim.dom.window.close()
}

console.log('PASS: PN-BUG-002 resume scroll stability across IME hide/show clamp, 120Hz animations, native focus drift, user touch release, title-fold guard & reading-only resume')
