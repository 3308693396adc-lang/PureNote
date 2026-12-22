import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { JSDOM } from 'jsdom'
import vm from 'node:vm'

const dom = new JSDOM('<!DOCTYPE html><html><body><div id="editor"></div></body></html>', {
  pretendToBeVisual: true,
  url: 'http://127.0.0.1/',
})
const { window } = dom
window.RecordingBridge = { postMessage() {} }
window.Range.prototype.getClientRects = () => []
window.Range.prototype.getBoundingClientRect = () => ({ top: 0, bottom: 0, left: 0, right: 0, width: 0, height: 0 })

vm.runInContext(
  readFileSync(new URL('../assets/editor/editor.js', import.meta.url), 'utf8'),
  vm.createContext(window),
)

const api = window.recordingEditor
const view = window.document.querySelector('.tiptap').editor.view

function dispatchPaste({ plain = '', html = '' }) {
  const event = new window.Event('paste', { bubbles: true, cancelable: true })
  event.clipboardData = {
    items: [],
    getData(type) {
      if (type === 'text/plain') return plain
      if (type === 'text/html') return html
      return ''
    },
  }
  view.dom.dispatchEvent(event)
  return event.defaultPrevented
}

// 1. Full Markdown with YAML frontmatter, table, nested lists, tree codeblock, taskList, orderedList
api.setHtml('<p></p>')
api.focus()

const sampleMd = `---
id: fe7a2f64-972d-440e-a6c9-87c8ef6be68a
title: 思维导图测试：把一年过成有节奏的样子
---
# 把一年过成有节奏的样子

> 一份用于测试 Markdown 层级与脑图结构的示例大纲

## 1. 年度主题

- 一句话主题：**稳、慢、有回甘**
- 三个关键词
  - 身体：睡够、吃得干净

## 2. 四个季度节奏

| 季度 | 重心 | 关键动作 | 交付物 |
| --- | --- | --- | --- |
| Q1 | 打地基 | 作息回正、清掉旧账 | 一张作息表 |
| Q2 | 发力 | 主项目推进到 60% | 中期复盘 |
| Q3 | 收成 | 输出与分享 | 两篇长文 |
| Q4 | 回望 | 整理、取舍、预留空白 | 年度复盘 |

## 4. 树状脑图

\`\`\`text
年度主题
├── 身体
│   └── 睡眠 7.5h
└── 成长
    └── 每月一本书
\`\`\`

## 5. 反清单

- [ ] 不为了打卡而打卡
- [x] 不排满每一天

## 6. 复盘模板

1. 这季最值得的一件事？
2. 什么在悄悄消耗我？`

assert.equal(dispatchPaste({ plain: sampleMd, html: '<span>| ignored |</span>' }), true)

const docDom = new JSDOM(api.getHtml()).window.document
const table = docDom.querySelector('table')
assert.ok(table, 'Expected <table> after pasting Markdown table')
const headers = Array.from(table.querySelectorAll('th')).map(th => th.textContent.trim())
assert.deepEqual(headers, ['季度', '重心', '关键动作', '交付物'])
const rows = Array.from(table.querySelectorAll('tr'))
assert.equal(rows.length, 5)
assert.equal(rows[1].querySelector('td')?.textContent.trim(), 'Q1')
assert.equal(rows[4].querySelector('td')?.textContent.trim(), 'Q4')
assert.ok(docDom.querySelector('h1')?.textContent.includes('把一年过成有节奏的样子'))
assert.ok(docDom.querySelector('blockquote')?.textContent.includes('示例大纲'))
assert.ok(docDom.querySelector('pre code')?.textContent.includes('├── 身体'))
assert.equal(docDom.querySelectorAll('li[data-type="taskItem"]').length, 2)
assert.equal(docDom.querySelectorAll('ol li').length, 2)
assert.ok(!api.getHtml().includes('fe7a2f64-972d-440e'), 'YAML frontmatter must be stripped')

// Undo restores empty paragraph cleanly
api.undo()
assert.equal(new JSDOM(api.getHtml()).window.document.querySelectorAll('table').length, 0)

// 2. Short separator markdown table (`| - | - |`)
api.setHtml('<p></p>')
api.focus()
assert.equal(dispatchPaste({ plain: '| 列A | 列B |\n| - | - |\n| 1 | 2 |' }), true)
assert.equal(new JSDOM(api.getHtml()).window.document.querySelectorAll('table tr').length, 2)

// 3. Pasting inside a codeBlock must NOT convert Markdown to table
api.setHtml('<pre><code>hello</code></pre>')
view.dispatch(view.state.tr.setSelection(view.state.selection.constructor.create(view.state.doc, 6)))
dispatchPaste({ plain: '| A | B |\n| --- | --- |\n| 1 | 2 |' })
const codeDoc = new JSDOM(api.getHtml()).window.document
assert.equal(codeDoc.querySelectorAll('table').length, 0)
assert.ok(codeDoc.querySelector('pre code')?.textContent.includes('hello'))

// 4. Sanitizing clipboard HTML tables containing nested lists/images
api.setHtml('<p></p>')
api.focus()
const dirtyHtml = '<p>引言</p><table><thead><tr><th>项目</th><th>要点</th></tr></thead><tbody><tr><td>阶段一</td><td><ul><li>步骤A</li><li>步骤B</li></ul><img src="x.png"></td></tr></tbody></table>'
assert.equal(dispatchPaste({ html: dirtyHtml, plain: '引言\n阶段一 步骤A' }), true)
const cleanDoc = new JSDOM(api.getHtml()).window.document
assert.equal(cleanDoc.querySelectorAll('table').length, 1)
assert.equal(cleanDoc.querySelectorAll('table ul, table img').length, 0)
assert.ok(cleanDoc.querySelector('table')?.textContent.includes('步骤A'))
assert.ok(cleanDoc.querySelector('table')?.textContent.includes('步骤B'))

console.log('PASS: Markdown paste converts GFM/short tables, lists, tasks, code blocks; preserves codeBlock paste; sanitizes HTML tables; supports undo')
