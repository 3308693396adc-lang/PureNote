import { JSDOM } from 'jsdom'
import { readFileSync } from 'fs'
import vm from 'node:vm'

const dom = new JSDOM('<!DOCTYPE html><html><body><div id="editor"></div></body></html>', {
  pretendToBeVisual: true,
  url: 'http://127.0.0.1/',
})
const { window } = dom
window.RecordingBridge = { postMessage() {} }
const context = vm.createContext(window)
vm.runInContext(readFileSync(new URL('../assets/editor/editor.js', import.meta.url), 'utf8'), context)
const html = '<h1>标题</h1><p>普通 <strong>粗</strong> <em>斜</em> <u>下</u> <s>删</s> <a href="https://example.com">链接</a></p><ul><li><p>圆点</p><ul><li><p>缩进</p></li></ul></li></ul><ol><li><p>序号</p></li></ol><ul data-type="taskList"><li data-type="taskItem" data-checked="true"><label><input type="checkbox" checked="checked"><span></span></label><div><p>完成</p></div></li></ul><blockquote><p>引用</p></blockquote><table><tbody><tr><th><p>列</p></th><th><p>值</p></th></tr><tr><td><p>甲</p></td><td><p>乙</p></td></tr></tbody></table>'
window.recordingEditor.setHtml(html)
const out = window.recordingEditor.getHtml()
console.log(out)
if (!out.includes('<table') || !out.includes('taskItem') || !out.includes('<h1>')) {
  console.error('MISSING STRUCTURE')
  process.exit(1)
}
console.log('EDITOR_HTML_OK')
window.recordingEditor.setHtml('<p></p>')
window.recordingEditor.table()
window.recordingEditor.image('http://127.0.0.1/image.png', 'assets/image.png', '图片')
const withImage = new JSDOM(window.recordingEditor.getHtml()).window.document
const image = withImage.querySelector('img')
if (!image || image.closest('table,li') || image.getAttribute('data-vault-src') !== 'assets/image.png') {
  throw new Error('Image inserted into table must be preserved outside the table')
}
console.log('EDITOR_TABLE_IMAGE_OK')
