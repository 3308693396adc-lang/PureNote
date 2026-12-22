import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { JSDOM } from 'jsdom'
import vm from 'node:vm'

const indexHtml = readFileSync(new URL('./index.html', import.meta.url), 'utf8')
const editorBundle = readFileSync(new URL('../assets/editor/editor.js', import.meta.url), 'utf8')

function createMobileTypingSim() {
  const dom = new JSDOM(indexHtml, {
    pretendToBeVisual: true,
    url: 'http://127.0.0.1/?theme=light',
    userAgent: 'Mozilla/5.0 (Linux; Android 15; Pixel 9) AppleWebKit/537.36 Chrome/131.0.0.0 Mobile Safari/537.36',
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

  vm.runInContext(editorBundle, vm.createContext(window))
  const api = window.recordingEditor
  const view = window.document.querySelector('.tiptap').editor.view
  return { window, api, view, messages }
}

// 1. Long document (600 paragraphs): typing must NEVER trigger O(N) full doc.textContent allocation
//    and must stay completely silent on IPC during Android IME composing
{
  const sim = createMobileTypingSim()
  const longHtml = Array.from(
    { length: 600 },
    (_, i) => `<p>第 ${i + 1} 段长笔记内容用于检验手机端持续输入的性能与输入法组合态稳定性。</p>`,
  ).join('')
  sim.api.setHtml(longHtml)

  const endPos = sim.view.state.doc.content.size - 1
  sim.view.dispatch(
    sim.view.state.tr.setSelection(
      sim.view.state.selection.constructor.create(sim.view.state.doc, endPos, endPos),
    ),
  )

  const docProto = Object.getPrototypeOf(sim.view.state.doc)
  const origDesc = Object.getOwnPropertyDescriptor(docProto, 'textContent')
  let textContentCalls = 0
  Object.defineProperty(docProto, 'textContent', {
    configurable: true,
    get() {
      textContentCalls++
      return origDesc.get.call(this)
    },
  })

  sim.messages.length = 0
  sim.window.document.dispatchEvent(new sim.window.Event('compositionstart'))
  assert.equal(sim.api.isComposing(), true)
  const startMsg = sim.messages.find(m => m.type === 'composing' && m.active === true)
  assert.ok(startMsg, 'Must notify host when IME composition starts')

  // Simulate 25 intermediate pinyin strokes inside composition
  for (let i = 0; i < 25; i++) {
    sim.view.dom.dispatchEvent(
      new sim.window.KeyboardEvent('keydown', { key: 'Process', keyCode: 229, isComposing: true, bubbles: true }),
    )
    const pos = sim.view.state.selection.from
    sim.view.dispatch(sim.view.state.tr.insertText('n', pos))
  }

  assert.equal(textContentCalls, 0, 'Transaction handler must use O(1) empty check, never full doc.textContent')
  assert.equal(
    sim.messages.filter(m => m.type === 'update').length,
    0,
    'Must NOT spam update IPC during active IME composition',
  )
  assert.equal(
    sim.messages.filter(m => m.type === 'state').length,
    0,
    'Must NOT spam state IPC / Flutter setState rebuilds during active IME composition',
  )

  // Composition ends: single coalesced composing=false + update + state emitted
  sim.window.document.dispatchEvent(new sim.window.Event('compositionend'))
  assert.equal(sim.api.isComposing(), false)
  assert.ok(sim.messages.some(m => m.type === 'composing' && m.active === false))
  assert.equal(sim.messages.filter(m => m.type === 'update').length, 1, 'Exactly one coalesced update after compositionend')
  assert.equal(sim.messages.filter(m => m.type === 'state').length, 1, 'Exactly one state sync after compositionend')
  assert.ok(sim.api.getHtml().includes('nnnnnnnnnnnnnnnnnnnnnnnnn'), 'Typed text must be intact without corruption or duplication')

  // Restore prototype descriptor
  Object.defineProperty(docProto, 'textContent', origDesc)
  sim.window.close()
}

// 2. Rapid non-composing typing deduplicates identical state IPC and coalesces update IPC
{
  const sim = createMobileTypingSim()
  sim.api.setHtml('<p>起始文本</p>')
  const endPos = sim.view.state.doc.content.size - 1
  sim.view.dispatch(
    sim.view.state.tr.setSelection(
      sim.view.state.selection.constructor.create(sim.view.state.doc, endPos, endPos),
    ),
  )
  // Prime undo state with 1 char first
  sim.view.dispatch(sim.view.state.tr.insertText('A', sim.view.state.selection.from))
  await new Promise(r => setTimeout(r, 170))

  sim.messages.length = 0
  for (let i = 0; i < 30; i++) {
    const pos = sim.view.state.selection.from
    sim.view.dispatch(sim.view.state.tr.insertText('x', pos))
  }
  const immediateStates = sim.messages.filter(m => m.type === 'state').length
  const immediateUpdates = sim.messages.filter(m => m.type === 'update').length
  assert.equal(immediateStates, 0, 'Unchanged toolbar state must emit 0 redundant state IPC messages across 30 keystrokes')
  assert.equal(immediateUpdates, 1, 'Rapid burst should emit 1 leading update immediately and coalesce the rest')

  await new Promise(r => setTimeout(r, 180))
  const totalUpdates = sim.messages.filter(m => m.type === 'update').length
  assert.equal(totalUpdates, 2, 'Exactly 1 leading + 1 trailing coalesced update for a 30-keystroke burst')
  assert.ok(sim.api.getHtml().includes('A' + 'x'.repeat(30)))
  sim.window.close()
}

// 3. Blur safely resets stuck composition state if an OEM IME drops compositionend
{
  const sim = createMobileTypingSim()
  sim.api.setHtml('<p>测试</p>')
  sim.messages.length = 0
  sim.window.document.dispatchEvent(new sim.window.Event('compositionstart'))
  assert.equal(sim.api.isComposing(), true)
  sim.view.dispatch(sim.view.state.tr.insertText('字', sim.view.state.selection.from))
  sim.window.dispatchEvent(new sim.window.Event('blur'))
  assert.equal(sim.api.isComposing(), false, 'Blur must recover if OEM IME never fired compositionend')
  assert.ok(sim.messages.some(m => m.type === 'composing' && m.active === false))
  assert.ok(sim.messages.some(m => m.type === 'update'), 'Pending composition update must flush on blur so edits are never lost')
  sim.window.close()
}

console.log('PASS: PN-BUG-007 O(1) doc-empty check, IME composing IPC silence, state dedupe, update coalescing & blur recovery')
