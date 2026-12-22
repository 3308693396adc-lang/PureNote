import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {JSDOM} from 'jsdom'
import vm from 'node:vm'
const dom = new JSDOM('<div id="editor"></div>', {pretendToBeVisual:true,url:'http://127.0.0.1'})
const {window}=dom
let lastBridgeState=null
window.RecordingBridge={postMessage(raw){try{const msg=JSON.parse(raw);if(msg.type==='state')lastBridgeState=msg}catch{}}}
window.Range.prototype.getClientRects=()=>[]
window.Range.prototype.getBoundingClientRect=()=>({top:0,bottom:0,left:0,right:0,width:0,height:0})
vm.runInContext(readFileSync(new URL('../assets/editor/editor.js',import.meta.url),'utf8'),vm.createContext(window))
const api=window.recordingEditor, view=window.document.querySelector('.tiptap').editor.view
const select=(a,b=a)=>view.dispatch(view.state.tr.setSelection(view.state.selection.constructor.create(view.state.doc,a,b)))
for (const text of ['中文荧光标记','English words','中文 English 混排']) {
  api.setHtml(`<p>${text}</p><p>跨行 second line</p>`)
  select(1,view.state.doc.content.size-1)
  assert.equal(api.captureFormatSelection(),true)
  // Native toolbar/keyboard can collapse the live DOM selection while a sheet is open.
  select(1)
  assert.equal(api.setTextColor('red'),true)
  let red=api.getHtml(); assert.ok(red.includes('data-recording-color="red"'))
  api.captureFormatSelection(); select(1)
  assert.equal(api.setHighlight('yellow'),true)
  const both=api.getHtml(); assert.ok(both.includes('data-recording-highlight="yellow"')); assert.ok(both.includes('data-recording-color="red"'))
  api.undo(); assert.equal(api.getHtml(),red)
  api.redo(); assert.equal(api.getHtml(),both)
  api.captureFormatSelection(); select(1); api.setTextColor('blue')
  assert.ok(api.getHtml().includes('data-recording-highlight="yellow"'))
  api.captureFormatSelection(); select(1); api.setHighlight(null)
  assert.ok(!api.getHtml().includes('data-recording-highlight')); assert.ok(api.getHtml().includes('data-recording-color="blue"'))
  api.captureFormatSelection(); select(1); api.setTextColor(null)
  assert.ok(!api.getHtml().includes('data-recording-color'))
}
api.setHtml('<p><span data-recording-highlight="yellow">first</span> <span data-recording-highlight="pink">second</span></p>')
select(1,13); api.captureFormatSelection(); select(1); api.setTextColor('green')
assert.ok(api.getHtml().includes('data-recording-highlight="yellow"')); assert.ok(api.getHtml().includes('data-recording-highlight="pink"'))
const saved=api.getHtml(); api.setHtml(saved); assert.equal(api.getHtml(),saved)
select(2,5); api.captureFormatSelection(); view.dispatch(view.state.tr.insertText('X',1)); select(1); assert.equal(api.setTextColor('purple'),true)
assert.ok(api.getHtml().includes('data-recording-color="purple"'))
api.setHtml('<p>中文 English 原生失焦</p>')
select(4,11)
// Android collapses the range before Flutter's onPressed can capture it.
select(11)
assert.equal(api.captureFormatSelection(),true)
assert.equal(api.setTextColor('red'),true)
assert.ok(api.getHtml().includes('data-recording-color="red">English'))
select(11)
assert.equal(api.captureFormatSelection(),true)
assert.equal(api.setHighlight('yellow'),true)
assert.ok(api.getHtml().includes('data-recording-highlight="yellow"'))
view.dom.dispatchEvent(new window.Event('pointerdown', {bubbles:true}))
select(1)
assert.equal(api.captureFormatSelection(),false)

// Simulate Windows WebView2 HWND / Android PlatformView blur + collapsed DOM selection
// before invoking floating toolbar formatting commands (bold, italic, heading, quote, lists, colors, link).
const simulateBlurLoss = () => {
  view.dom.dispatchEvent(new window.FocusEvent('blur', {bubbles:false}))
  window.dispatchEvent(new window.Event('blur'))
  select(1)
}

api.setHtml('<p>温润纸墨 Amber Studio 正文段落</p><p>第二行内容</p>')
select(6, 18) // "Amber Studio"
simulateBlurLoss()
api.bold()
assert.ok(api.getHtml().includes('<strong>Amber Studio</strong>'), `Expected bold on blurred selection, got: ${api.getHtml()}`)

simulateBlurLoss()
api.italic()
assert.ok(api.getHtml().includes('<em>Amber Studio</em>') || api.getHtml().includes('<strong><em>Amber Studio</em></strong>'), `Expected italic on blurred selection, got: ${api.getHtml()}`)

simulateBlurLoss()
assert.equal(api.setHighlight('yellow'), true)
assert.ok(api.getHtml().includes('data-recording-highlight="yellow"'), `Expected direct highlight after blur, got: ${api.getHtml()}`)

simulateBlurLoss()
assert.equal(api.setTextColor('orange'), true)
assert.ok(api.getHtml().includes('data-recording-color="orange"'), `Expected direct textColor after blur, got: ${api.getHtml()}`)

simulateBlurLoss()
api.link('https://example.org/studio')
assert.ok(api.getHtml().includes('href="https://example.org/studio"'), `Expected link on blurred selection, got: ${api.getHtml()}`)

// Block-level commands after blur restore target block rather than jumping to wrong line
api.setHtml('<p>第一段引子</p><p>目标标题行</p>')
select(8, 13) // "目标标题行"
simulateBlurLoss()
api.heading(2)
assert.ok(api.getHtml().includes('<h2>目标标题行</h2>'), `Expected h2 on blurred second paragraph, got: ${api.getHtml()}`)

simulateBlurLoss()
api.quote()
assert.ok(api.getHtml().includes('<blockquote><h2>目标标题行</h2></blockquote>'), `Expected blockquote after blur, got: ${api.getHtml()}`)

api.setHtml('<p>列表首项</p>')
select(1, 5)
simulateBlurLoss()
api.bullet()
assert.ok(api.getHtml().includes('<ul><li><p>列表首项</p></li></ul>'), `Expected bulletList after blur, got: ${api.getHtml()}`)

// Explicit keyboard navigation collapse clears cached range
api.setHtml('<p>导航折叠测试</p>')
select(1, 5)
view.dom.dispatchEvent(new window.KeyboardEvent('keydown', {key:'ArrowRight', bubbles:true}))
select(5)
assert.equal(api.captureFormatSelection(), false)

// Clearing document clears cached range
api.setHtml('<p>待清空文档</p>')
select(1, 6)
api.setHtml('')
assert.equal(api.captureFormatSelection(), false)

// Windows WebView2 controller.focus() firing DOM focus BEFORE script execution must not discard cached blur selection
api.setHtml('<p>前言</p><p>Windows 焦点竞态验证</p>')
select(5, 12) // "Windows"
simulateBlurLoss()
view.dom.dispatchEvent(new window.FocusEvent('focus', {bubbles:false}))
api.bold()
assert.ok(api.getHtml().includes('<strong>Windows</strong>'), `Expected bold to survive premature focus event, got: ${api.getHtml()}`)

// Collapsed caret in paragraph 2 survives blur + reset-to-pos-1 for block commands
api.setHtml('<p>首段不动</p><p>次段光标变标题</p>')
select(9) // collapsed caret inside second paragraph
simulateBlurLoss() // resets live selection to pos=1 (first paragraph)
api.heading(2)
assert.ok(api.getHtml().startsWith('<p>首段不动</p><h2>次段光标变标题</h2>'), `Expected second paragraph to become h2 without touching first paragraph, got: ${api.getHtml()}`)

// Task list sink/lift after blur + collapse outside list
api.setHtml('<p>导语</p><ul data-type="taskList"><li data-type="taskItem" data-checked="false"><label><input type="checkbox"><span></span></label><div><p>父任务</p></div></li><li data-type="taskItem" data-checked="false"><label><input type="checkbox"><span></span></label><div><p>子任务</p></div></li></ul>')
let subTaskPos = null
view.state.doc.descendants((node, pos) => { if (node.isText && node.text === '子任务') subTaskPos = pos + 1 })
assert.ok(subTaskPos !== null)
select(subTaskPos)
simulateBlurLoss() // collapses to pos=1 (<p>导语</p>, outside taskList!)
assert.equal(lastBridgeState?.task, true, 'Expected blurred state to retain task=true')
api.sink()
const sunkHtml = api.getHtml()
assert.equal((sunkHtml.match(/<ul data-type="taskList">/g) || []).length, 2, `Expected nested taskList after sink, got: ${sunkHtml}`)
simulateBlurLoss()
api.lift()
assert.equal((api.getHtml().match(/<ul data-type="taskList">/g) || []).length, 1, `Expected lifted taskList after lift, got: ${api.getHtml()}`)

// Table toolbar visibility (inTable: true) and row/column mutations after blur + collapse outside table
api.setHtml('<p>表格前导段落</p><table><tbody><tr><th><p>列一</p></th><th><p>列二</p></th></tr><tr><td><p>甲</p></td><td><p>乙</p></td></tr></tbody></table>')
let cellPos = null
view.state.doc.descendants((node, pos) => { if (node.isText && node.text === '甲') cellPos = pos + 1 })
assert.ok(cellPos !== null)
select(cellPos)
assert.equal(lastBridgeState?.inTable, true)
simulateBlurLoss() // collapses to pos=1 (<p>表格前导段落</p>, outside table!)
assert.equal(lastBridgeState?.inTable, true, 'Expected blurred state to keep inTable=true so floating table buttons stay mounted')
api.addRow()
assert.equal((api.getHtml().match(/<tr>/g) || []).length, 3, `Expected 3 rows after blurred addRow, got: ${api.getHtml()}`)
simulateBlurLoss()
api.addColumn()
assert.equal((api.getHtml().match(/<th/g) || []).length, 3, `Expected 3 columns after blurred addColumn, got: ${api.getHtml()}`)
simulateBlurLoss()
api.deleteColumn()
assert.equal((api.getHtml().match(/<th/g) || []).length, 2, `Expected 2 columns after blurred deleteColumn, got: ${api.getHtml()}`)
simulateBlurLoss()
api.deleteRow()
assert.equal((api.getHtml().match(/<tr>/g) || []).length, 2, `Expected 2 rows after blurred deleteRow, got: ${api.getHtml()}`)

// scrollToEdge drives window.scrollTo, documentElement/scrollingElement.scrollTop and document.body.scrollTop
let lastWindowScroll = null
window.scrollTo = (opts) => { lastWindowScroll = opts }
const rootEl = window.document.scrollingElement || window.document.documentElement
const editorHostEl = window.document.getElementById('editor')
Object.defineProperty(rootEl, 'scrollHeight', { value: 2480, configurable: true })
Object.defineProperty(window.document.body, 'scrollHeight', { value: 2640, configurable: true })
Object.defineProperty(editorHostEl, 'scrollHeight', { value: 2890, configurable: true })
assert.equal(api.scrollToEdge('invalid'), false)
assert.equal(api.scrollToEdge('bottom'), true)
assert.equal(lastWindowScroll?.top, 2890)
assert.equal(rootEl.scrollTop, 2890)
assert.equal(window.document.body.scrollTop, 2890)
assert.equal(api.scrollToEdge('top'), true)
assert.equal(lastWindowScroll?.top, 0)
assert.equal(rootEl.scrollTop, 0)
assert.equal(window.document.body.scrollTop, 0)

// Annotation upgrades: applyComment preserves existing color + highlight, canApplyComment detects ok/existing/conflict,
// Ctrl+Alt+M shortcut posts comment-add-request / comment-open, and focusComment/setCommentPreviews work safely
const bridgeMessages = []
const origBridge = window.RecordingBridge.postMessage
window.RecordingBridge.postMessage = (raw) => {
  origBridge(raw)
  try { bridgeMessages.push(JSON.parse(raw)) } catch {}
}
api.setAnnotationsEnabled(true)
api.setHtml('<p>前言 <span data-recording-color="blue" data-recording-highlight="yellow">重点句子</span> 后文</p>')
const annId = '11111111-2222-4333-8444-555555555555'
let focusFrom = null, focusTo = null
view.state.doc.descendants((node, pos) => {
  if (node.isText && node.text === '重点句子') { focusFrom = pos; focusTo = pos + node.nodeSize }
})
assert.ok(focusFrom !== null && focusTo !== null)
select(focusFrom, focusTo)
assert.equal(api.captureCommentSelection(), '重点句子')
assert.equal(api.canApplyComment(), 'ok')
assert.equal(api.applyComment(annId), true)
const annotatedHtml = api.getHtml()
assert.ok(annotatedHtml.includes(`data-recording-comment="${annId}"`), `Expected comment mark, got: ${annotatedHtml}`)
assert.ok(annotatedHtml.includes('data-recording-color="blue"'), `Expected applyComment to preserve text color, got: ${annotatedHtml}`)
assert.ok(annotatedHtml.includes('data-recording-highlight="yellow"'), `Expected applyComment to preserve highlight, got: ${annotatedHtml}`)
assert.equal(api.commentAnchors()[annId], '重点句子')

// Selecting the already-annotated phrase reports existing:<id>, overlapping reports overlap:<ids> and allows nesting!
select(focusFrom, focusTo)
assert.equal(api.canApplyComment(), `existing:${annId}`)
select(1, focusTo)
assert.equal(api.canApplyComment(), `overlap:${annId}`)

// Nesting annotation: annotate full sentence containing already-annotated phrase
const outerAnnId = '22222222-3333-4444-8555-666666666666'
select(1, focusTo + 3) // "前言 重点句子 后文"
assert.equal(api.captureCommentSelection(), '前言 重点句子 后文')
assert.equal(api.applyComment(outerAnnId), true)
assert.equal(api.commentAnchors()[annId], '重点句子')
assert.equal(api.commentAnchors()[outerAnnId], '前言 重点句子 后文')
const nestedHtml = api.getHtml()
assert.ok(nestedHtml.includes(`data-recording-comment="${annId},${outerAnnId}"`), `Expected stacked comment IDs, got: ${nestedHtml}`)
assert.ok(nestedHtml.includes('data-comment-depth="2"'), `Expected stacked depth marker, got: ${nestedHtml}`)
assert.ok(nestedHtml.includes('data-recording-color="blue"'), 'Expected nested comment to preserve text color')
assert.ok(nestedHtml.includes('data-recording-highlight="yellow"'), 'Expected nested comment to preserve highlight')
assert.equal(api.focusComment(annId), true)
assert.equal(api.focusComment(outerAnnId), true)

// Inner-inside-outer nesting: annotate a sub-word inside an already-annotated phrase
const innerSubId = '33333333-4444-4555-8666-777777777777'
select(focusFrom, focusFrom + 2) // "重点"
assert.equal(api.captureCommentSelection(), '重点')
assert.equal(api.applyComment(innerSubId), true)
assert.equal(api.commentAnchors()[innerSubId], '重点')
assert.equal(api.commentAnchors()[annId], '重点句子')
assert.equal(api.commentAnchors()[outerAnnId], '前言 重点句子 后文')

// Removing one comment preserves stacked sibling comments & formatting
api.removeComment(innerSubId)
assert.equal(api.commentAnchors()[innerSubId], undefined)
assert.equal(api.commentAnchors()[annId], '重点句子')
assert.equal(api.commentAnchors()[outerAnnId], '前言 重点句子 后文')
api.removeComment(outerAnnId)
assert.equal(api.commentAnchors()[outerAnnId], undefined)
assert.equal(api.commentAnchors()[annId], '重点句子')

// Ctrl+Alt+M on existing exact annotation emits comment-open; on plain or overlapping selection emits comment-add-request
bridgeMessages.length = 0
select(focusFrom, focusTo)
view.dom.dispatchEvent(new window.KeyboardEvent('keydown', { key: 'm', ctrlKey: true, altKey: true, bubbles: true }))
assert.ok(bridgeMessages.some(m => m.type === 'comment-open' && m.id === annId), 'Expected Ctrl+Alt+M on existing comment to emit comment-open')

bridgeMessages.length = 0
select(1, focusTo) // "前言 重点句子" (overlapping)
view.dom.dispatchEvent(new window.KeyboardEvent('keydown', { key: 'm', ctrlKey: true, altKey: true, bubbles: true }))
assert.ok(bridgeMessages.some(m => m.type === 'comment-add-request' && m.text === '前言 重点句子'), 'Expected Ctrl+Alt+M on overlapping selection to emit comment-add-request')

bridgeMessages.length = 0
select(1, 3) // "前言"
view.dom.dispatchEvent(new window.KeyboardEvent('keydown', { key: 'm', ctrlKey: true, altKey: true, bubbles: true }))
assert.ok(bridgeMessages.some(m => m.type === 'comment-add-request' && m.text === '前言'), 'Expected Ctrl+Alt+M on plain selection to emit comment-add-request')

assert.equal(api.setCommentPreviews({ [annId]: '这是批注内容' }), true)
assert.equal(api.focusComment(annId), true)
assert.equal(api.focusComment('99999999-9999-4999-8999-999999999999'), false)

// Selection translation: captureTranslationSelection returns text + surrounding context + markedContext,
// Ctrl+Alt+T posts translate-request, dismissSelectionChrome clears live selection while keeping commentBookmark,
// and replaceCommentSelection / applyComment remain fully functional after dismissSelectionChrome.
api.setHtml('<p>Students make better use of feedback in class.</p>')
select(29, 37) // "feedback"
const capturedTr = api.captureTranslationSelection()
assert.equal(capturedTr.text, 'feedback')
assert.equal(capturedTr.context, 'Students make better use of feedback in class.')
assert.equal(capturedTr.markedContext, 'Students make better use of <<<feedback>>> in class.')
bridgeMessages.length = 0
view.dom.dispatchEvent(new window.KeyboardEvent('keydown', { key: 't', ctrlKey: true, altKey: true, bubbles: true }))
assert.ok(
  bridgeMessages.some(
    m => m.type === 'translate-request' &&
      m.text === 'feedback' &&
      m.context.includes('Students make better use of feedback') &&
      m.markedContext === 'Students make better use of <<<feedback>>> in class.',
  ),
  'Expected Ctrl+Alt+T to emit translate-request with surrounding context and markedContext',
)
assert.equal(view.state.selection.empty, true, 'Expected Ctrl+Alt+T to collapse live selection via dismissSelectionChrome')
assert.equal(lastBridgeState?.selection, '', 'Expected bridge state selection to clear after dismissSelectionChrome')
assert.equal(api.replaceCommentSelection('反馈'), true)
assert.ok(api.getHtml().includes('use of 反馈 in class'), `Expected replaced text, got: ${api.getHtml()}`)
api.undo()
assert.ok(api.getHtml().includes('use of feedback in class'), 'Expected undo to restore pre-translation text')

// Cross-paragraph context extraction: selecting an entire short paragraph or a single word inside it
// still captures neighboring paragraphs with an exact <<<...>>> anchor, and dismissSelectionChrome
// dismisses live selection chrome without breaking subsequent annotation save.
api.setHtml(
  '<p>[3:45] Code used to arrive a few pull requests at a time.</p>' +
  '<p>and it almost feels organic,</p>' +
  '<p>[4:02] like a living system growing on its own.</p>',
)
let lineFrom = null, lineTo = null, organicFrom = null, organicTo = null
view.state.doc.descendants((node, pos) => {
  if (node.isText && node.text === 'and it almost feels organic,') {
    lineFrom = pos
    lineTo = pos + node.nodeSize
    const idx = node.text.indexOf('organic')
    organicFrom = pos + idx
    organicTo = organicFrom + 'organic'.length
  }
})
assert.ok(lineFrom !== null && organicFrom !== null)
select(lineFrom, lineTo)
const fullLineCap = api.captureTranslationSelection()
assert.equal(fullLineCap.text, 'and it almost feels organic,')
assert.ok(fullLineCap.markedContext.includes('<<<and it almost feels organic,>>>'), `Expected anchored line context, got: ${fullLineCap.markedContext}`)
assert.ok(fullLineCap.markedContext.includes('Code used to arrive'), 'Expected previous paragraph in cross-paragraph context')
assert.ok(fullLineCap.markedContext.includes('like a living system'), 'Expected next paragraph in cross-paragraph context')

select(organicFrom, organicTo)
const wordCap = api.captureTranslationSelection()
assert.equal(wordCap.text, 'organic')
assert.ok(wordCap.markedContext.includes('and it almost feels <<<organic>>>,'), `Expected anchored word context, got: ${wordCap.markedContext}`)
assert.ok(wordCap.markedContext.includes('Code used to arrive'), 'Expected preceding context for single word')
assert.ok(wordCap.markedContext.includes('like a living system'), 'Expected following context for single word')

// Simulate active DOM selection range before dismissSelectionChrome
const domRange = window.document.createRange()
domRange.selectNodeContents(view.dom)
const activeDomSel = window.getSelection()
activeDomSel.removeAllRanges()
activeDomSel.addRange(domRange)
assert.equal(activeDomSel.rangeCount, 1)

bridgeMessages.length = 0
assert.equal(api.dismissSelectionChrome(), true)
assert.equal(window.document.documentElement.dataset.editorBlurred, 'true')
assert.equal(view.state.selection.empty, true)
assert.equal(window.getSelection().rangeCount, 0)
assert.ok(bridgeMessages.some(m => m.type === 'state' && m.selection === ''), 'Expected empty selection state after dismissSelectionChrome')
assert.ok(bridgeMessages.some(m => m.type === 'focus-change' && m.focused === false), 'Expected focus-change=false after dismissSelectionChrome')
const trAnnId = '44444444-5555-4666-8777-888888888888'
assert.equal(api.applyComment(trAnnId), true, 'Expected commentBookmark to survive dismissSelectionChrome for Save as Annotation')
assert.equal(api.commentAnchors()[trAnnId], 'organic')

// Full-width desktop canvas CSS & annotation chrome verification in index.html + assets/editor/index.html
const webHtml = readFileSync(new URL('./index.html', import.meta.url), 'utf8')
const assetHtml = readFileSync(new URL('../assets/editor/index.html', import.meta.url), 'utf8')
assert.equal(webHtml, assetHtml, 'Expected app/editor_web/index.html and app/assets/editor/index.html to match byte-for-byte')
assert.ok(!webHtml.includes('max-width: 820px'), 'Expected #editor narrow 820px cap to be removed')
assert.ok(webHtml.includes('max-width: none;'), 'Expected #editor to expand full width')
assert.ok(webHtml.includes('id="recording-selection-bubble"'), 'Expected selection annotation bubble in index.html')
assert.ok(webHtml.includes('id="recording-comment-tooltip"'), 'Expected comment preview tooltip in index.html')
assert.ok(webHtml.includes('--line: #cfd8e8;'), 'Expected deepened light editor hairline CSS variable')

console.log('PASS: Chinese/English/mixed multi-line; native collapse before capture; blur selection/caret recovery across bold/italic/heading/quote/list/task-sink-lift/table-ops/color/highlight/link & premature focus; scrollToEdge top/bottom; annotation preservation/conflict/shortcut/focus; full-width index.html sync; independent marks; undo/redo; reload; bookmark mapping; explicit caret & clear cancel cached range')
dom.window.close()
