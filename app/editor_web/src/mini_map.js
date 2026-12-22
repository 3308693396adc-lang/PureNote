import { Node } from '@tiptap/core'

// A normal fenced code block is readable and lossless in the Markdown source.
// Only opt into the diagram view for an outline we can round-trip exactly.
const language = 'language-purenote-map-v1'

export function readOutline(source) {
  const lines = source.split('\n')
  if (lines.length > 64) return null
  const rows = []
  for (const line of lines) {
    const match = /^( {0,12})- (.+)$/.exec(line)
    if (!match || !match[2].trim() || match[2].length > 160) return null
    const depth = match[1].length / 2
    if (!Number.isInteger(depth) || (!rows.length ? depth !== 0 :
        depth === 0 || depth > rows[rows.length - 1].depth + 1)) return null
    rows.push({depth, title: match[2]})
  }
  return rows
}

function control(label, action, callback) {
  const button = document.createElement('button')
  button.type = 'button'
  button.textContent = label
  button.dataset.action = action
  button.addEventListener('click', callback)
  return button
}

function showMap(source, zh) {
  const dialog = document.createElement('dialog')
  dialog.className = 'map-viewer'
  dialog.setAttribute('aria-label', zh ? '小脑图' : 'Mini map')
  const stage = document.createElement('div')
  stage.className = 'map-stage'
  const tree = source.cloneNode(true)
  tree.removeAttribute('style')
  stage.append(tree)
  const bar = document.createElement('div')
  const percent = document.createElement('output')
  const pointers = new Map()
  let x = 0, y = 0, scale = 1, minimum = 1

  function paint() {
    // Keep at least one edge in reach even after a long drag.
    x = Math.max(Math.min(0, stage.clientWidth - tree.offsetWidth * scale) - 24,
      Math.min(x, Math.max(0, stage.clientWidth - tree.offsetWidth * scale) + 24))
    y = Math.max(Math.min(0, stage.clientHeight - tree.offsetHeight * scale) - 24,
      Math.min(y, Math.max(0, stage.clientHeight - tree.offsetHeight * scale) + 24))
    tree.style.transform = 'translate(' + x + 'px,' + y + 'px) scale(' + scale + ')'
    percent.value = Math.round(scale * 100) + '%'
  }
  function fit() {
    minimum = scale = Math.min(1,
      Math.max(1, stage.clientWidth - 24) / (tree.offsetWidth || 1),
      Math.max(1, stage.clientHeight - 24) / (tree.offsetHeight || 1))
    x = (stage.clientWidth - tree.offsetWidth * scale) / 2
    y = (stage.clientHeight - tree.offsetHeight * scale) / 2
    paint()
  }
  function zoom(factor, cx = stage.clientWidth / 2, cy = stage.clientHeight / 2) {
    const next = Math.min(6, Math.max(minimum, scale * factor))
    x = cx - (cx - x) * next / scale
    y = cy - (cy - y) * next / scale
    scale = next
    paint()
  }
  function gesture() {
    const [a, b = a] = pointers.values()
    const rect = stage.getBoundingClientRect()
    return {cx: (a.clientX + b.clientX) / 2 - rect.left,
      cy: (a.clientY + b.clientY) / 2 - rect.top,
      distance: Math.hypot(a.clientX - b.clientX, a.clientY - b.clientY)}
  }
  stage.onpointerdown = event => {
    if (pointers.size >= 2) return
    stage.setPointerCapture(event.pointerId)
    pointers.set(event.pointerId, event)
  }
  stage.onpointermove = event => {
    if (!pointers.has(event.pointerId)) return
    const before = gesture()
    pointers.set(event.pointerId, event)
    const after = gesture()
    x += after.cx - before.cx
    y += after.cy - before.cy
    zoom(before.distance ? after.distance / before.distance : 1, after.cx, after.cy)
  }
  stage.onlostpointercapture = stage.onpointerup = stage.onpointercancel =
    event => pointers.delete(event.pointerId)
  stage.addEventListener('wheel', event => {
    event.preventDefault()
    const rect = stage.getBoundingClientRect()
    zoom(Math.exp(-event.deltaY * .002), event.clientX - rect.left, event.clientY - rect.top)
  }, {passive: false})
  function close() {
    window.removeEventListener('resize', fit)
    dialog.remove()
  }
  dialog.onclose = close
  bar.append(control('−', 'out', () => zoom(1 / 1.4)), percent,
    control('+', 'in', () => zoom(1.4)),
    control(zh ? '适应' : 'Fit', 'fit', fit),
    control(zh ? '关闭' : 'Close', 'close', close))
  dialog.append(stage, bar)
  document.body.append(dialog)
  if (dialog.showModal) dialog.showModal()
  else dialog.open = true
  fit()
  // Start at reading size, keeping the root visible on narrow screens.
  if (scale < 1) {
    scale = 1
    x = Math.max(12, (stage.clientWidth - tree.offsetWidth) / 2)
    y = (stage.clientHeight - tree.offsetHeight) / 2
    paint()
  }
  window.addEventListener('resize', fit)
  return close
}

export function miniMapExtension(edit, isZh) {
  return Node.create({
    name: 'miniMap',
    group: 'block',
    atom: true,
    addAttributes() {
      return {outline: {default: '', rendered: false}}
    },
    parseHTML() {
      return [{
        tag: 'pre',
        priority: 120,
        getAttrs(element) {
          const code = element.firstElementChild
          if (!code?.matches('code.' + language) || element.textContent !== code.textContent) return false
          return readOutline(code.textContent) ? {outline: code.textContent} : false
        },
      }]
    },
    renderHTML({node}) {
      return ['pre', ['code', {class: language}, node.attrs.outline]]
    },
    renderText({node}) { return node.attrs.outline },
    addNodeView() {
      return ({node, getPos}) => {
        const dom = document.createElement('div')
        dom.className = 'mini-map'
        dom.contentEditable = 'false'
        const tree = document.createElement('div')
        tree.className = 'mini-map-tree'
        const preview = document.createElement('div')
        preview.className = 'mini-map-preview'
        preview.append(tree)
        dom.append(preview)
        const levels = [tree]
        const rows = readOutline(node.attrs.outline)
        for (const {depth, title} of rows) {
          const branch = document.createElement('div')
          const label = document.createElement('span')
          label.textContent = title
          const children = document.createElement('div')
          branch.append(label, children)
          levels[depth].append(branch)
          levels[depth + 1] = children
        }
        let closeViewer
        const open = () => { closeViewer = showMap(tree, isZh()) }
        preview.addEventListener('click', open)
        const count = document.createElement('span')
        count.className = 'mini-map-count'
        count.textContent = rows.length + (isZh() ? ' 个节点' : ' nodes')
        dom.append(count, control(isZh() ? '编辑脑图' : 'Edit map', 'edit', () => edit(getPos(), node)),
          control(isZh() ? '放大查看' : 'Expand', 'expand', open))
        const layout = () => {
          if (!preview.clientWidth || !tree.offsetWidth) return
          const scale = Math.max(.8, Math.min(1, preview.clientWidth / tree.offsetWidth,
            176 / tree.offsetHeight))
          const height = tree.offsetHeight * scale
          const width = tree.offsetWidth * scale
          const left = Math.max(0, (preview.clientWidth - width) / 2)
          const top = Math.min(0, (176 - height) / 2)
          preview.style.height = Math.ceil(Math.min(height, 176)) + 'px'
          preview.classList.toggle('is-tall', height > 176)
          tree.style.transform = 'translate(' + left + 'px,' + top + 'px) scale(' + scale + ')'
        }
        const observer = window.ResizeObserver && new ResizeObserver(layout)
        observer?.observe(preview)
        observer?.observe(tree)
        return {dom, stopEvent: () => true, ignoreMutation: () => true,
          destroy() { observer?.disconnect(); closeViewer?.() }}
      }
    },
  })
}
