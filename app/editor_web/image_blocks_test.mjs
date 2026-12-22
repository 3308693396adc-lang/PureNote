import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {JSDOM} from 'jsdom'
import vm from 'node:vm'

const dom = new JSDOM('<div id="editor"></div>', {pretendToBeVisual:true,url:'http://127.0.0.1'})
const {window} = dom
const events=[]
window.RecordingBridge={postMessage: x=>events.push(JSON.parse(x))}
window.Range.prototype.getClientRects=()=>[]
window.Range.prototype.getBoundingClientRect=()=>({top:0,bottom:0,left:0,right:0,width:0,height:0})
vm.runInContext(readFileSync(new URL('../assets/editor/editor.js',import.meta.url),'utf8'),vm.createContext(window))
const api=window.recordingEditor
const view=window.document.querySelector('.tiptap').editor.view
api.setHtml('<p>Original text</p><p>After</p>')
view.dispatch(view.state.tr.setSelection(view.state.selection.constructor.create(view.state.doc,9)))
api.captureScanSelection()
assert.equal(api.insertImages([{src:'http://127.0.0.1/a.png',vaultSrc:'assets/a.png'}, {src:'http://127.0.0.1/b.png',vaultSrc:'assets/b.png'}]),true)
const saved=api.getHtml()
assert.match(saved,/Original/)
assert.match(saved,/text/)
assert.equal(window.document.querySelectorAll('img').length,2)
const positions=[]
view.state.doc.descendants((node,pos)=>{if(node.type.name==='image')positions.push(pos)})
assert.equal(api.removeImage(positions[0],'assets/other.png'),false)
assert.equal(api.removeImage(positions[0],'assets/a.png'),true)
assert.equal(window.document.querySelectorAll('img').length,1)
assert.match(api.getHtml(),/assets\/b.png/)
api.undo()
assert.equal(window.document.querySelectorAll('img').length,2)
api.redo()
assert.equal(window.document.querySelectorAll('img').length,1)
api.setHtml(saved)
assert.equal(window.document.querySelectorAll('img').length,2)
const image=window.document.querySelector('img')
image.click()
window.document.querySelector('.recording-image-menu').click()
assert.equal(events.at(-1).type,'image-open')
assert.equal(events.at(-1).src,'assets/a.png')
// The same image node identity is checked by the host before removal.
assert.match(api.getHtml(),/data-vault-src="assets\/a.png"/)
api.setHtml('<table><tr><td><p>Cell remains</p></td></tr></table><p>After table</p>')
view.dispatch(view.state.tr.setSelection(view.state.selection.constructor.create(view.state.doc,4)))
api.captureScanSelection()
assert.equal(api.insertImages([{src:'x',vaultSrc:'assets/c.png'}]),true)
assert.equal(window.document.querySelectorAll('table img').length,0)
assert.equal(window.document.querySelectorAll('img').length,1)
assert.match(api.getHtml(),/Cell remains/)
console.log('PASS: multi-image cursor insertion; stable references; guarded removal; undo/redo; reload; table safety')
dom.window.close()
