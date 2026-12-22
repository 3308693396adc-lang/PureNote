import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { JSDOM } from 'jsdom'
import vm from 'node:vm'

const dom = new JSDOM('<div id="editor"></div>', {pretendToBeVisual:true,url:'http://127.0.0.1'})
const {window}=dom
window.RecordingBridge={postMessage(){}}
window.Range.prototype.getClientRects=()=>[]
window.Range.prototype.getBoundingClientRect=()=>({top:0,bottom:0,left:0,right:0,width:0,height:0})
vm.runInContext(readFileSync(new URL('../assets/editor/editor.js',import.meta.url),'utf8'),vm.createContext(window))
const api=window.recordingEditor
const view=window.document.querySelector('.tiptap').editor.view
const select=(a,b=a)=>view.dispatch(view.state.tr.setSelection(view.state.selection.constructor.create(view.state.doc,a,b)))

api.setHtml('<p>Selection must stay intact</p>')
select(2,7)
const savedSelection = {from:view.state.selection.from,to:view.state.selection.to}
const savedHtml = api.getHtml()
let scrollArgs = null
window.scrollTo = (value) => { scrollArgs = value }
assert.equal(api.scrollToEdge('top'), true)
assert.equal(scrollArgs.top, 0)
assert.equal(api.scrollToEdge('bottom'), true)
assert.equal(api.scrollToEdge('invalid'), false)
assert.deepEqual({from:view.state.selection.from,to:view.state.selection.to}, savedSelection)
assert.equal(api.getHtml(), savedHtml)
console.log('PASS: navigation preserves selection and document')

api.setHtml('<p>原文 <strong>选中文字</strong> 尾部</p>')
select(4,8)
assert.equal(api.setTextColor('red'), true)
assert.equal(api.setHighlight('yellow'), true)
const styled = api.getHtml()
assert.ok(styled.includes('data-recording-color="red"'))
assert.ok(styled.includes('data-recording-highlight="yellow"'))
api.undo()
assert.ok(!api.getHtml().includes('data-recording-highlight="yellow"'))
api.redo()
assert.equal(api.getHtml(), styled)
api.setHtml(styled)
assert.equal(api.getHtml(), styled)
select(4,8)
api.setTextColor(null)
assert.ok(!api.getHtml().includes('data-recording-color="red"'))
assert.ok(api.getHtml().includes('data-recording-highlight="yellow"'))
api.setHighlight(null)
assert.ok(!api.getHtml().includes('data-recording-highlight="yellow"'))
console.log('PASS: color and highlight coexist, undo and reload')

api.setHtml('<p>学习 English 原始文字</p>')
select(1,3)
assert.equal(api.captureCommentSelection(), '学习')
const annotation = '9c4165ad-e95f-4b34-b234-1ae627dce006'
assert.equal(api.applyComment(annotation), true)
assert.deepEqual(Array.from(api.commentIds()), [annotation])
assert.equal(api.commentAnchors()[annotation], '学习')
assert.ok(api.getHtml().includes(`data-recording-comment="${annotation}"`))
view.dispatch(view.state.tr.insertText('前缀',1))
assert.deepEqual(Array.from(api.commentIds()), [annotation])
api.removeComment(annotation)
assert.deepEqual(Array.from(api.commentIds()), [])
api.undo()
assert.deepEqual(Array.from(api.commentIds()), [annotation])
api.setHtml('<p>句子不能错误关联</p>')
select(1,3); api.captureCommentSelection()
view.dispatch(view.state.tr.insertText('更改',1,3))
assert.equal(api.applyComment(annotation), false)
assert.deepEqual(Array.from(api.commentIds()), [])
api.setHtml('<p>旧句子 和 新句子</p>')
select(1,4);api.captureCommentSelection();api.applyComment(annotation)
select(7,10);api.captureCommentSelection()
assert.equal(api.reassignComment(annotation), true)
assert.equal(api.commentAnchors()[annotation], '新句子')
console.log('PASS: comments track text edits and reject changed selections')

api.setHtml('<h2>Original</h2><p><strong>原有粗体</strong> tail <em>format</em></p><table><tr><td><p>单元格</p></td></tr></table>')
select(13,15)
api.captureScanSelection()
const before=api.getHtml()
assert.equal(api.insertScanText('中文 <b>literal</b> & English 123\n\n下一段',false),true)
const inserted=api.getHtml()
assert.ok(inserted.includes('<strong>原有粗体</strong>'))
assert.ok(inserted.includes('<em>format</em>') && inserted.includes('<table'))
assert.ok(inserted.includes('&lt;b&gt;literal&lt;/b&gt;') && !inserted.includes('<b>literal'))
assert.ok(inserted.includes('<br><br>'))
api.undo();assert.equal(api.getHtml(),before)
api.redo();assert.equal(api.getHtml(),inserted)
console.log('PASS: selected original text, rich formatting and table retained; literal OCR, undo/redo')

api.setHtml('<p>保留原文</p>')
select(2);api.captureScanSelection()
// Another editor transaction maps the saved bookmark while the scan view is open.
view.dispatch(view.state.tr.insertText('X',1))
api.insertScanText('光标插入',false)
assert.equal(view.state.doc.textContent,'X保光标插入留原文')
console.log('PASS: bookmark survives intervening transactions')

api.setHtml('<p><strong>原文</strong></p><p>结尾</p>')
const source=api.getHtml()
const long=Array.from({length:1000},(_,i)=>`第${i}段 中文 English 123; ${'长文本'.repeat(12)}`).join('\n')
assert.equal(api.insertScanText(long,true),true)
const output=api.getHtml()
assert.ok(output.startsWith(source))
assert.equal((output.match(/<p>/g)||[]).length,1002)
api.undo();assert.equal(api.getHtml(),source)
api.redo();assert.equal(api.getHtml(),output)
console.log('PASS: 1000-paragraph append is one undoable edit; original content retained')

api.setHtml('<table><tr><td><p>单元格原文</p></td></tr></table><p>outside</p>')
const tableOriginal=view.state.doc.textContent
select(5);api.captureScanSelection();api.insertScanText('中英\nEnglish',false)
const table=api.getHtml()
assert.equal(view.state.doc.textContent.replace('中英English',''),tableOriginal)
assert.ok(table.includes('<td') && table.includes('<br>'))
console.log('PASS: multi-line insertion inside a table retains cell and outside content')
dom.window.close()
