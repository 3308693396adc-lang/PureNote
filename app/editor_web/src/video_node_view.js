import { closeHistory } from '@tiptap/pm/history'

const OPEN_ICON =
  '<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M15 3h6v6"></path><path d="M10 14 21 3"></path><path d="M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6"></path></svg>'

const DELETE_ICON =
  '<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M3 6h18"></path><path d="M8 6V4a1 1 0 0 1 1-1h6a1 1 0 0 1 1 1v2"></path><path d="M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6"></path></svg>'

function isZh() {
  return String(document?.documentElement?.lang || '').toLowerCase().startsWith('zh')
}

export function videoNodeView({ node, editor, getPos }, post) {
  let current = node
  let drag = null

  const dom = document.createElement('div')
  dom.className = 'recording-video-block'
  dom.contentEditable = 'false'

  const header = document.createElement('div')
  header.className = 'recording-video-bar'

  const titleEl = document.createElement('span')
  titleEl.className = 'recording-video-title'

  const actions = document.createElement('div')
  actions.className = 'recording-video-actions'

  const openBtn = document.createElement('button')
  openBtn.type = 'button'
  openBtn.className = 'recording-video-btn'
  openBtn.innerHTML = OPEN_ICON

  const deleteBtn = document.createElement('button')
  deleteBtn.type = 'button'
  deleteBtn.className = 'recording-video-btn is-danger'
  deleteBtn.innerHTML = DELETE_ICON

  actions.append(openBtn, deleteBtn)
  header.append(titleEl, actions)

  const video = document.createElement('video')
  video.controls = true
  video.playsInline = true
  video.preload = 'metadata'
  video.draggable = false
  video.setAttribute('playsinline', '')
  video.setAttribute('controlsList', 'nodownload')

  const handle = document.createElement('button')
  handle.className = 'recording-image-resize recording-video-resize'
  handle.type = 'button'
  handle.textContent = '↘'

  dom.append(header, video, handle)

  function labels() {
    const zh = isZh()
    const rawTitle = String(current.attrs.title || '').trim()
    titleEl.textContent = rawTitle || (zh ? '视频' : 'Video')
    openBtn.title = openBtn.ariaLabel = zh ? '使用系统播放器打开' : 'Open externally'
    deleteBtn.title = deleteBtn.ariaLabel = zh ? '删除视频' : 'Delete video'
    handle.title = handle.ariaLabel = zh ? '调整视频大小' : 'Resize video'
  }

  function maxWidth() {
    const style = window.getComputedStyle(editor.view.dom)
    return Math.max(
      180,
      editor.view.dom.clientWidth -
        (parseFloat(style.paddingLeft) || 0) -
        (parseFloat(style.paddingRight) || 0),
    )
  }

  function paint() {
    const nextSrc = current.attrs.src || ''
    if (video.getAttribute('src') !== nextSrc) {
      video.src = nextSrc
    }
    if (
      current.attrs.vaultSrc &&
      video.getAttribute('data-vault-src') !== current.attrs.vaultSrc
    ) {
      video.setAttribute('data-vault-src', current.attrs.vaultSrc)
    }
    if (current.attrs.title) {
      video.setAttribute('data-title', current.attrs.title)
    } else {
      video.removeAttribute('data-title')
    }
    const width = Number(current.attrs.displayWidth)
    const nextWidth = width > 0 ? `${width}px` : ''
    if (dom.style.width !== nextWidth) dom.style.width = nextWidth
    labels()
  }

  function select() {
    const at = getPos()
    if (typeof at === 'number') editor.commands.setNodeSelection(at)
    labels()
  }

  function triggerAction(event, actionName) {
    event.preventDefault()
    event.stopPropagation()
    const at = getPos()
    if (typeof at === 'number') {
      post({
        type: 'video-open',
        src: current.attrs.vaultSrc || '',
        title: current.attrs.title || '',
        at,
        action: actionName,
      })
    }
  }

  const preventFocus = (event) => {
    event.preventDefault()
    event.stopPropagation()
  }

  header.addEventListener('click', (event) => {
    event.stopPropagation()
    select()
  })
  openBtn.addEventListener('pointerdown', preventFocus)
  openBtn.addEventListener('click', (event) => triggerAction(event, 'external'))
  deleteBtn.addEventListener('pointerdown', preventFocus)
  deleteBtn.addEventListener('click', (event) => triggerAction(event, 'delete'))

  function commit(width) {
    const at = getPos()
    if (typeof at !== 'number') return
    const value = Math.round(Math.max(180, Math.min(maxWidth(), width)))
    editor.view.dispatch(closeHistory(editor.state.tr))
    editor.view.dispatch(
      editor.state.tr.setNodeMarkup(at, undefined, { ...current.attrs, displayWidth: value }),
    )
    editor.view.dispatch(closeHistory(editor.state.tr))
  }

  handle.addEventListener('pointerdown', (event) => {
    if (event.button !== undefined && event.button !== 0) return
    event.preventDefault()
    event.stopPropagation()
    select()
    const rect = dom.getBoundingClientRect()
    drag = {
      id: event.pointerId,
      x: event.clientX,
      y: event.clientY,
      width: rect.width || 360,
      ratio: rect.height > 0 ? rect.width / rect.height : 16 / 9,
    }
    handle.setPointerCapture?.(event.pointerId)
  })
  handle.addEventListener('pointermove', (event) => {
    if (!drag || event.pointerId !== drag.id) return
    event.preventDefault()
    event.stopPropagation()
    const dx = event.clientX - drag.x
    const dy = (event.clientY - drag.y) * drag.ratio
    const delta = Math.abs(dx) >= Math.abs(dy) ? dx : dy
    dom.style.width = `${Math.max(180, Math.min(maxWidth(), drag.width + delta))}px`
  })
  handle.addEventListener('pointerup', (event) => {
    if (!drag || event.pointerId !== drag.id) return
    event.preventDefault()
    event.stopPropagation()
    const width = parseFloat(dom.style.width)
    drag = null
    handle.releasePointerCapture?.(event.pointerId)
    if (Number.isFinite(width)) commit(width)
  })
  handle.addEventListener('pointercancel', () => {
    drag = null
    paint()
  })

  paint()
  return {
    dom,
    update(updated) {
      if (updated.type !== current.type) return false
      current = updated
      if (!drag) paint()
      return true
    },
    selectNode() {
      dom.classList.add('recording-image-selected')
      labels()
    },
    deselectNode() {
      dom.classList.remove('recording-image-selected')
    },
    stopEvent(event) {
      return (
        event.target === video ||
        event.target === handle ||
        header.contains(event.target) ||
        Boolean(drag)
      )
    },
    ignoreMutation() {
      return true
    },
  }
}
