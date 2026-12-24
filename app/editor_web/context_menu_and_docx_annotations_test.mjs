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

// 1. DOCX sidecar annotation hydration with prefix/suffix disambiguation & zero update emission
api.setAnnotationsEnabled(true)
api.setHtml(
  '<table><tbody>' +
  '<tr><td><p>First note with block size inside cell A.</p></td>' +
  '<td><p>Second note with <strong>block size</strong> inside cell B.</p></td></tr>' +
  '</tbody></table>',
)

const idA = 'aaaaaaaa-1111-4111-8111-111111111111'
const idB = 'bbbbbbbb-2222-4222-8222-222222222222'
const idOverlap = 'cccccccc-3333-4333-8333-333333333333'

messages.length = 0
const hydratedCount = api.hydrateComments([
  { id: idB, quote: 'block size', prefix: 'Second note with ', suffix: ' inside cell B.' },
  { id: idA, quote: 'block size', prefix: 'First note with ', suffix: ' inside cell A.' },
  { id: idOverlap, quote: 'note with block size', prefix: 'Second ', suffix: ' inside cell B.' },
])
assert.equal(hydratedCount, 3, 'Expected all 3 sidecar annotations to hydrate across table cells and inline bold')
assert.equal(messages.some(m => m.type === 'update'), false, 'hydrateComments must NOT emit update/dirty')
assert.equal(api.commentAnchors()[idA], 'block size')
assert.equal(api.commentAnchors()[idB], 'block size')
assert.equal(api.commentAnchors()[idOverlap], 'note with block size')

// Verify idB actually hydrated inside cell B (next to "Second note with ")
const htmlAfterHydrate = api.getHtml()
assert.ok(htmlAfterHydrate.includes(`data-recording-comment="${idB},${idOverlap}"`) || htmlAfterHydrate.includes(`data-recording-comment="${idOverlap},${idB}"`), `Expected overlapping comment marks on cell B, got: ${htmlAfterHydrate}`)
// Verify original DOCX text content stays 100% intact and bold formatting is preserved
const textAfterHydrate = window.document.querySelector('.tiptap').textContent
assert.ok(textAfterHydrate.includes('Second note with block size inside cell B.'), `Original DOCX text must remain intact, got: ${textAfterHydrate}`)
assert.ok(textAfterHydrate.includes('First note with block size inside cell A.'), `Original DOCX text must remain intact, got: ${textAfterHydrate}`)
assert.ok(htmlAfterHydrate.includes('<strong>'), 'Original inline bold formatting must remain intact')

// Re-hydrating is idempotent
assert.equal(api.hydrateComments([{ id: idA, quote: 'block size' }]), 1)

// 2. applyComment / reassignComment / removeComment with emitUpdate: false do NOT trigger dirty/update
let targetFrom = null, targetTo = null
view.state.doc.descendants((node, pos) => {
  if (node.isText && node.text.includes('cell A.')) {
    const idx = node.text.indexOf('cell A')
    targetFrom = pos + idx
    targetTo = targetFrom + 'cell A'.length
  }
})
assert.ok(targetFrom !== null)
select(targetFrom, targetTo)
const anchorCtx = api.captureCommentAnchorContext()
assert.equal(anchorCtx.text, 'cell A')
assert.ok(anchorCtx.prefix.includes('inside '))
assert.ok(anchorCtx.suffix.startsWith('.'))

const idDocxNew = 'dddddddd-4444-4444-8444-444444444444'
messages.length = 0
assert.equal(api.applyComment(idDocxNew, { emitUpdate: false }), true)
assert.equal(messages.some(m => m.type === 'update'), false, 'applyComment({emitUpdate: false}) must NOT emit update')
assert.equal(api.commentAnchors()[idDocxNew], 'cell A')

messages.length = 0
assert.equal(api.removeComment(idDocxNew, { emitUpdate: false }), true)
assert.equal(messages.some(m => m.type === 'update'), false, 'removeComment({emitUpdate: false}) must NOT emit update')
assert.equal(api.commentAnchors()[idDocxNew], undefined)

// 3. captureTranslationSelection returns prefix and suffix
select(targetFrom, targetTo)
const trCap = api.captureTranslationSelection()
assert.equal(trCap.text, 'cell A')
assert.ok(trCap.prefix.includes('inside '))
assert.ok(trCap.suffix.startsWith('.'))

// 4. Right-click context menu preserves selection and exposes annotate, translate, cut, copy, paste, select-all
api.setHtml('<p>Type of randomisation; details of any restriction (such as blocking and block size)</p>')
let bsFrom = null, bsTo = null
view.state.doc.descendants((node, pos) => {
  if (node.isText && node.text.includes('block size)')) {
    const idx = node.text.indexOf('block size)')
    bsFrom = pos + idx
    bsTo = bsFrom + 'block size)'.length
  }
})
assert.ok(bsFrom !== null)
select(bsFrom, bsTo)

// Right pointerdown (button === 2) must NOT clear selection or dismiss selection state
const hostEl = window.document.getElementById('editor')
hostEl.dispatchEvent(new window.MouseEvent('pointerdown', { button: 2, bubbles: true }))
assert.equal(view.state.selection.empty, false, 'Right-click pointerdown must preserve live selection')

// Dispatch contextmenu
const ctxEv = new window.MouseEvent('contextmenu', { clientX: 120, clientY: 80, bubbles: true, cancelable: true })
hostEl.dispatchEvent(ctxEv)
assert.equal(ctxEv.defaultPrevented, true, 'Editor contextmenu should suppress default browser menu')

const menuEl = window.document.getElementById('recording-context-menu')
assert.ok(menuEl && !menuEl.hidden, 'Custom context menu should be visible')
const menuActions = Array.from(menuEl.querySelectorAll('[data-action]')).map(el => el.dataset.action)
assert.deepEqual(menuActions, ['annotate', 'translate', 'text-color', 'highlight', 'cut', 'copy', 'paste', 'select-all'])

// Click 'annotate' emits comment-add-request with preserved selection
messages.length = 0
menuEl.querySelector('[data-action="annotate"]').click()
assert.equal(menuEl.hidden, true, 'Menu should close after click')
assert.ok(messages.some(m => m.type === 'comment-add-request' && m.text === 'block size)'))

// Re-open context menu and click 'translate'
select(bsFrom, bsTo)
hostEl.dispatchEvent(new window.MouseEvent('contextmenu', { clientX: 120, clientY: 80, bubbles: true, cancelable: true }))
messages.length = 0
menuEl.querySelector('[data-action="translate"]').click()
assert.ok(
  messages.some(
    m => m.type === 'translate-request' &&
      m.text === 'block size)' &&
      m.markedContext.includes('<<<block size)>>>') &&
      m.prefix.includes('blocking and '),
  ),
  'Context menu Translate should emit markedContext, prefix, and suffix',
)

// Re-open context menu and click 'copy' (execCommand absent/false falls back to clipboard-copy)
window.document.execCommand = () => false
select(bsFrom, bsTo)
hostEl.dispatchEvent(new window.MouseEvent('contextmenu', { clientX: 120, clientY: 80, bubbles: true, cancelable: true }))
messages.length = 0
menuEl.querySelector('[data-action="copy"]').click()
assert.ok(messages.some(m => m.type === 'clipboard-copy' && m.text === 'block size)'))

// Re-open context menu and click 'cut' (fallback copies text and deletes selection)
select(bsFrom, bsTo)
hostEl.dispatchEvent(new window.MouseEvent('contextmenu', { clientX: 120, clientY: 80, bubbles: true, cancelable: true }))
messages.length = 0
menuEl.querySelector('[data-action="cut"]').click()
assert.ok(messages.some(m => m.type === 'clipboard-copy' && m.text === 'block size)'))
assert.ok(!api.getHtml().includes('block size)'), `Expected cut to remove selection, got: ${api.getHtml()}`)

// Re-open context menu and click 'paste' -> posts clipboard-paste, then insertClipboardText inserts text / Markdown
hostEl.dispatchEvent(new window.MouseEvent('contextmenu', { clientX: 120, clientY: 80, bubbles: true, cancelable: true }))
messages.length = 0
menuEl.querySelector('[data-action="paste"]').click()
assert.ok(messages.some(m => m.type === 'clipboard-paste'))
assert.equal(api.insertClipboardText('区组大小)'), true)
assert.ok(api.getHtml().includes('区组大小)'), `Expected pasted text in HTML, got: ${api.getHtml()}`)

// Insert markdown table via insertClipboardText
api.setHtml('<p></p>')
select(1)
assert.equal(api.insertClipboardText('| A | B |\n| --- | --- |\n| 1 | 2 |'), true)
assert.ok(api.getHtml().includes('<table'), 'insertClipboardText should convert pasted Markdown tables')

// Select-all from context menu
hostEl.dispatchEvent(new window.MouseEvent('contextmenu', { clientX: 40, clientY: 40, bubbles: true, cancelable: true }))
menuEl.querySelector('[data-action="select-all"]').click()
assert.equal(view.state.selection.empty, false)

// Desktop selection bubble color & highlight buttons emit mark-color-request / mark-highlight-request
api.setHtml('<p>Type of randomisation; blocking and block size)</p>')
select(1, 12)
messages.length = 0
window.document.getElementById('recording-bubble-color').click()
assert.ok(messages.some(m => m.type === 'mark-color-request'), 'Expected bubble Color button to emit mark-color-request')
select(1, 12)
messages.length = 0
window.document.getElementById('recording-bubble-highlight').click()
assert.ok(messages.some(m => m.type === 'mark-highlight-request'), 'Expected bubble Highlight button to emit mark-highlight-request')

// Touch / mobile / Android MUST NOT intercept contextmenu (so native selection handles work freely with zero Ctrl+ hints)
api.setContextMenuEnabled(false)
api.hideContextMenu()
select(1, 12)
const mobileCtxEv = new window.MouseEvent('contextmenu', { clientX: 80, clientY: 120, bubbles: true, cancelable: true })
hostEl.dispatchEvent(mobileCtxEv)
assert.equal(mobileCtxEv.defaultPrevented, false, 'Mobile/Android contextmenu must NOT be prevented')
assert.equal(menuEl.hidden, true, 'Desktop context menu must stay hidden on mobile/Android long-press event')

// PN-BUG-035: Once touch/mobile selection settles, a compact system-style horizontal pill opens ABOVE the selection with ZERO Ctrl+ shortcuts
assert.equal(api.openTouchSelectionMenuNow(), true, 'Touch settled selection should open compact pill menu')
assert.equal(menuEl.hidden, false, 'Touch pill menu should be visible')
assert.equal(menuEl.dataset.touch, 'true', 'Touch menu should mark data-touch=true')
assert.equal(menuEl.dataset.layout, 'pill', 'Touch menu should render in system-style pill layout')
const touchActions = Array.from(menuEl.querySelectorAll('[data-action]')).map(el => el.dataset.action)
assert.deepEqual(touchActions, ['annotate', 'translate', 'text-color', 'highlight', 'copy', 'pill-more'])
assert.equal(menuEl.querySelectorAll('.recording-context-menu-shortcut').length, 0, 'Touch pill menu must never show Ctrl+ shortcuts')
assert.equal(menuEl.textContent.includes('Ctrl+'), false, 'Touch pill menu text must never contain Ctrl+')

// Clicking the overflow '...' button expands secondary actions (cut / paste / select-all) with a back button
menuEl.querySelector('[data-action="pill-more"]').click()
assert.equal(menuEl.hidden, false, 'Tapping overflow button should switch pill page instead of closing menu')
const touchMoreActions = Array.from(menuEl.querySelectorAll('[data-action]')).map(el => el.dataset.action)
assert.deepEqual(touchMoreActions, ['pill-back', 'cut', 'paste', 'select-all'])
menuEl.querySelector('[data-action="pill-back"]').click()
assert.deepEqual(
  Array.from(menuEl.querySelectorAll('[data-action]')).map(el => el.dataset.action),
  ['annotate', 'translate', 'text-color', 'highlight', 'copy', 'pill-more'],
  'Tapping pill-back should return to primary pill actions',
)

messages.length = 0
menuEl.querySelector('[data-action="text-color"]').click()
assert.equal(menuEl.hidden, true, 'Touch pill menu should close after tapping Text Color')
assert.ok(messages.some(m => m.type === 'mark-color-request'), 'Touch pill Text Color should emit mark-color-request')

select(1, 12)
assert.equal(api.openTouchSelectionMenuNow(), true)
messages.length = 0
menuEl.querySelector('[data-action="highlight"]').click()
assert.ok(messages.some(m => m.type === 'mark-highlight-request'), 'Touch pill Highlight should emit mark-highlight-request')

// Desktop right-click keeps vertical layout with keyboard shortcuts
api.setContextMenuEnabled(true)
select(1, 12)
hostEl.dispatchEvent(new window.MouseEvent('contextmenu', { clientX: 120, clientY: 80, bubbles: true, cancelable: true }))
assert.equal(menuEl.hidden, false)
assert.equal(menuEl.dataset.layout, 'vertical', 'Desktop context menu should stay in vertical layout')
assert.ok(menuEl.textContent.includes('Ctrl+C'), 'Desktop vertical menu should keep keyboard shortcuts')
api.hideContextMenu()

// Desktop left-drag selection must keep horizontal #recording-selection-bubble hidden (vertical menu is right-click only)
api.setContextMenuEnabled(true)
select(1, 12)
hostEl.dispatchEvent(new window.MouseEvent('pointerdown', { button: 0, bubbles: true }))
window.dispatchEvent(new window.MouseEvent('pointerup', { button: 0, bubbles: true }))
const bubbleEl = window.document.getElementById('recording-selection-bubble')
assert.equal(bubbleEl.hidden, true, 'Desktop horizontal selection bubble must stay hidden after left-drag selection')

// Coarse pointer media query also suppresses desktop contextmenu
const origMatchMedia = window.matchMedia
window.matchMedia = (q) => ({ matches: q.includes('coarse'), media: q })
const coarseCtxEv = new window.MouseEvent('contextmenu', { clientX: 80, clientY: 120, bubbles: true, cancelable: true })
hostEl.dispatchEvent(coarseCtxEv)
assert.equal(coarseCtxEv.defaultPrevented, false, 'Coarse-pointer contextmenu must NOT be prevented')
assert.equal(menuEl.hidden, true, 'Desktop context menu must stay hidden on coarse pointer devices')
window.matchMedia = origMatchMedia

// Right-clicking an image must NOT open the text context menu
api.setHtml('<p>Before</p><img src="http://127.0.0.1/img.png" data-vault-src="images/a.png" alt="a">')
const imgEl = window.document.querySelector('img[data-vault-src]')
assert.ok(imgEl)
api.hideContextMenu()
const imgCtxEv = new window.MouseEvent('contextmenu', { clientX: 30, clientY: 30, bubbles: true, cancelable: true })
imgEl.dispatchEvent(imgCtxEv)
assert.equal(menuEl.hidden, true, 'Image right-click should be handled by image popover, not text context menu')

// index.html sync verification
const srcHtml = readFileSync(new URL('./index.html', import.meta.url), 'utf8')
const assetHtml = readFileSync(new URL('../assets/editor/index.html', import.meta.url), 'utf8')
assert.equal(assetHtml, srcHtml, 'assets/editor/index.html must match editor_web/index.html byte-for-byte')
assert.ok(srcHtml.includes('id="recording-context-menu"'), 'index.html must declare #recording-context-menu')

// PN-BUG-038: Mobile multi-character handle drag must NOT lose the selection pill
// even when Android native teardrop handles swallow touchend/touchcancel,
// trigger transient IME composition/resize/scroll events, or flicker focus.
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

async function verifyMobileDragSelectionPill() {
  let mockRect = { top: 120, bottom: 144, left: 24, right: 84, width: 60, height: 24 }
  window.Range.prototype.getClientRects = () => [mockRect]
  window.Range.prototype.getBoundingClientRect = () => mockRect

  api.setContextMenuEnabled(false)
  api.setHtml('<p>红线测试文本内容</p>')
  view.focus()

  // Step 1: Initial single-char selection shows pill menu above selection
  select(2, 3) // '线'
  assert.equal(api.openTouchSelectionMenuNow(), true, 'Initial single-char selection should open pill menu')
  assert.equal(menuEl.hidden, false, 'Initial single-char pill must be visible')
  assert.equal(menuEl.dataset.layout, 'pill')

  // Step 2: Simulate dragging Android native teardrop handle across multiple chars ('红线测试'):
  // touchstart fires, native TouchSelectionController swallows touchend/touchcancel,
  // and selectionchange fires as selection expands.
  window.document.dispatchEvent(new window.Event('touchstart', { bubbles: true }))
  assert.equal(menuEl.hidden, true, 'Pill must hide immediately while user starts dragging handle')
  select(1, 3) // '红线'
  mockRect = { top: 120, bottom: 144, left: 16, right: 112, width: 96, height: 24 }
  window.document.dispatchEvent(new window.Event('selectionchange'))
  await sleep(110)
  assert.equal(menuEl.hidden, true, 'Pill should stay hidden during active drag debounce')
  select(1, 5) // '红线测试'
  mockRect = { top: 120, bottom: 144, left: 16, right: 168, width: 152, height: 24 }
  window.document.dispatchEvent(new window.Event('selectionchange'))

  // After user lifts finger off native handle (no touchend delivered), debounce restores pill
  await sleep(380)
  assert.equal(menuEl.hidden, false, 'PN-BUG-038: Pill MUST reappear after dragging to select multiple characters even without touchend')
  assert.equal(menuEl.dataset.layout, 'pill')
  messages.length = 0
  window.document.execCommand = () => false
  menuEl.querySelector('[data-action="copy"]').click()
  assert.ok(
    messages.some((m) => m.type === 'clipboard-copy' && m.text === '红线测试'),
    'Restored pill action must operate on the newly expanded multi-character selection',
  )

  // Step 3: Active touchmove suppresses premature popup, then pointercancel restores pill cleanly
  view.focus()
  select(1, 5)
  assert.equal(api.openTouchSelectionMenuNow(), true)
  window.document.dispatchEvent(new window.Event('touchstart', { bubbles: true }))
  select(1, 7) // '红线测试文本'
  window.document.dispatchEvent(new window.Event('selectionchange'))
  await sleep(140)
  window.document.dispatchEvent(new window.Event('touchmove', { bubbles: true }))
  await sleep(140)
  window.document.dispatchEvent(new window.Event('pointercancel', { bubbles: true }))
  await sleep(290)
  assert.equal(menuEl.hidden, false, 'PN-BUG-038: pointercancel must reset touch state and restore pill')

  // Step 4: Resize (e.g. IME candidate bar height switch) hides pill then restores once settled
  window.dispatchEvent(new window.Event('resize'))
  assert.equal(menuEl.hidden, true, 'Resize should temporarily hide stale pill position')
  await sleep(300)
  assert.equal(menuEl.hidden, false, 'PN-BUG-038: Pill must restore after viewport/IME resize with active selection')

  // Step 5: Selection scrolled completely off-screen must NOT float an orphaned pill
  mockRect = { top: -80, bottom: -56, left: 16, right: 168, width: 152, height: 24 }
  window.dispatchEvent(new window.Event('scroll'))
  await sleep(300)
  assert.equal(menuEl.hidden, true, 'Off-screen selection must keep pill hidden after scroll')

  // Bring selection back into viewport and confirm IME composing residual still restores multi-char selection
  mockRect = { top: 140, bottom: 164, left: 16, right: 168, width: 152, height: 24 }
  window.document.dispatchEvent(new window.Event('compositionstart', { bubbles: true }))
  select(1, 6)
  window.document.dispatchEvent(new window.Event('selectionchange'))
  await sleep(350)
  assert.equal(menuEl.hidden, false, 'PN-BUG-038: Non-empty multi-char touch selection must restore pill even if IME left composing active')
  window.document.dispatchEvent(new window.Event('compositionend', { bubbles: true }))
  await sleep(280)
  assert.equal(menuEl.hidden, false, 'Pill remains visible after compositionend with active selection')

  // Step 6: dismissSelectionChrome clears selection and must NOT spuriously reopen pill
  api.dismissSelectionChrome()
  await sleep(360)
  assert.equal(menuEl.hidden, true, 'dismissSelectionChrome must keep pill closed')

  // Step 7: Desktop right-click vertical menu still closes on resize and does NOT auto-reopen
  api.setContextMenuEnabled(true)
  view.focus()
  select(1, 5)
  hostEl.dispatchEvent(new window.MouseEvent('contextmenu', { clientX: 120, clientY: 80, bubbles: true, cancelable: true }))
  assert.equal(menuEl.hidden, false)
  assert.equal(menuEl.dataset.layout, 'vertical')
  window.dispatchEvent(new window.Event('resize'))
  await sleep(320)
  assert.equal(menuEl.hidden, true, 'Desktop vertical context menu must stay closed after resize')
}

await verifyMobileDragSelectionPill()

console.log('PASS: PN-BUG-030 & PN-BUG-038 DOCX sidecar annotations, custom right-click menu & mobile multi-char handle-drag pill stability')
dom.window.close()
