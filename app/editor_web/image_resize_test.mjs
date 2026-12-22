import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { JSDOM } from 'jsdom'
import vm from 'node:vm'
const dom=new JSDOM('<div id="editor"></div>',{pretendToBeVisual:true,url:'http://127.0.0.1'})
const {window}=dom;let updates=0
window.RecordingBridge={postMessage:raw=>{if(JSON.parse(raw).type==='update')updates++}}
window.Range.prototype.getClientRects=()=>[]
window.Range.prototype.getBoundingClientRect=()=>({top:0,bottom:0,left:0,right:0,width:0,height:0})
vm.runInContext(readFileSync(new URL('../assets/editor/editor.js',import.meta.url),'utf8'),vm.createContext(window))
const api=window.recordingEditor,view=window.document.querySelector('.tiptap').editor.view
const TextSelection=view.state.selection.constructor
Object.defineProperty(view.dom,'clientWidth',{value:600})
api.setHtml('<p>Before</p><img src="x.png" data-vault-src="assets/a.png"><p>After</p>')
const wrapper=window.document.querySelector('.recording-image-block'),image=wrapper.querySelector('img'),handle=wrapper.querySelector('.recording-image-resize')
wrapper.getBoundingClientRect=()=>({width:500,left:0,right:500,top:0,bottom:350,height:350})
image.click();assert(wrapper.classList.contains('recording-image-selected'))
function pointer(type,x){const e=new window.MouseEvent(type,{bubbles:true,cancelable:true,clientX:x,button:0});Object.defineProperty(e,'pointerId',{value:1});handle.dispatchEvent(e);return e}
const before=updates
assert(pointer('pointerdown',500).defaultPrevented)
for(let x=490;x>=300;x-=10)pointer('pointermove',x)
assert.equal(updates,before,'preview must not update the editor / Dart save queue on every move')
pointer('pointerup',300)
assert.equal(updates,before+1)
assert.match(api.getHtml(),/data-recording-width="300"/)
assert.match(api.getHtml(),/Before/);assert.match(api.getHtml(),/After/)
api.undo();assert.doesNotMatch(api.getHtml(),/data-recording-width/)
api.redo();assert.match(api.getHtml(),/data-recording-width="300"/)
const saved=api.getHtml();api.setHtml(saved)
assert.equal(window.document.querySelector('.recording-image-block').style.width,'300px')
assert.equal(window.document.querySelectorAll('img').length,1)
// Resize cancelled by the platform keeps the last committed width.
const h=window.document.querySelector('.recording-image-resize')
h.dispatchEvent(new window.MouseEvent('pointercancel',{bubbles:true}))
assert.match(api.getHtml(),/data-recording-width="300"/)
const block=window.document.querySelector('.recording-image-block')
block.getBoundingClientRect=()=>({width:300,height:150})
function drag(type,x,y){const e=new window.MouseEvent(type,{bubbles:true,cancelable:true,clientX:x,clientY:y,button:0});Object.defineProperty(e,'pointerId',{value:2});h.dispatchEvent(e)}
drag('pointerdown',300,150);drag('pointermove',300,200);drag('pointerup',300,200)
assert.match(api.getHtml(),/data-recording-width="400"/,'vertical drag respects the aspect ratio')
drag('pointerdown',300,150);drag('pointermove',2000,150);drag('pointerup',2000,150)
assert.match(api.getHtml(),/data-recording-width="600"/,'width is clamped to the editor')
let afterImage
view.state.doc.descendants((node,pos)=>{if(node.type.name==='image')afterImage=pos+node.nodeSize+1})
view.dispatch(view.state.tr.setSelection(TextSelection.create(view.state.doc,afterImage)))
const deletion=new window.InputEvent('beforeinput',{bubbles:true,cancelable:true,inputType:'deleteContentBackward'})
view.dom.dispatchEvent(deletion)
assert(deletion.defaultPrevented)
assert.equal(window.document.querySelectorAll('img').length,1,'deleting at a nearby text boundary selects the image first')
assert.equal(view.state.selection.node?.type.name,'image')
console.log('PASS: pointer drag preview, one transaction, undo/redo, persisted attributes, block isolation and cancellation')
dom.window.close()
