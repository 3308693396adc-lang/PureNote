import { closeHistory } from '@tiptap/pm/history'

const IMAGE_POPOVER_ID = 'recording-image-popover'

const ACTION_SPECS = [
  {
    id: 'recognize',
    zh: '识别为文字/表格',
    en: 'Recognize Text / Table',
    primary: true,
    icon: '<svg viewBox="0 0 24 24" width="15" height="15" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M4 7V5a1 1 0 0 1 1-1h2"></path><path d="M17 4h2a1 1 0 0 1 1 1v2"></path><path d="M20 17v2a1 1 0 0 1-1 1h-2"></path><path d="M7 20H5a1 1 0 0 1-1-1v-2"></path><rect x="7" y="7" width="10" height="10" rx="1.5"></rect><path d="M7 11h10"></path><path d="M11.5 11v6"></path></svg>',
  },
  {
    id: 'view',
    zh: '查看图片',
    en: 'View Image',
    icon: '<svg viewBox="0 0 24 24" width="15" height="15" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M15 3h6v6"></path><path d="M9 21H3v-6"></path><path d="m21 3-7 7"></path><path d="m3 21 7-7"></path></svg>',
  },
  {
    id: 'ai',
    zh: '询问 AI',
    en: 'Ask AI',
    icon: '<svg viewBox="0 0 24 24" width="15" height="15" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m12 3-1.9 5.8a2 2 0 0 1-1.3 1.3L3 12l5.8 1.9a2 2 0 0 1 1.3 1.3L12 21l1.9-5.8a2 2 0 0 1 1.3-1.3L21 12l-5.8-1.9a2 2 0 0 1-1.3-1.3Z"></path></svg>',
  },
  {
    id: 'copy',
    zh: '复制图片',
    en: 'Copy Image',
    icon: '<svg viewBox="0 0 24 24" width="15" height="15" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="9" y="9" width="13" height="13" rx="2"></rect><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"></path></svg>',
  },
  {
    id: 'delete',
    zh: '删除图片',
    en: 'Delete Image',
    danger: true,
    dividerBefore: true,
    icon: '<svg viewBox="0 0 24 24" width="15" height="15" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M3 6h18"></path><path d="M8 6V4a1 1 0 0 1 1-1h6a1 1 0 0 1 1 1v2"></path><path d="M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6"></path><path d="M10 11v6"></path><path d="M14 11v6"></path></svg>',
  },
]

const RECOGNIZE_CHIP_ICON =
  '<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="4" width="18" height="16" rx="2.5"></rect><path d="M3 10h18"></path><path d="M9 10v10"></path><path d="M15 10v10"></path></svg>'

let activePopoverState = null
let globalDismissBound = false

function isZh() {
  return String(document?.documentElement?.lang || '').toLowerCase().startsWith('zh')
}

function ensureImagePopover() {
  let popover = document.getElementById(IMAGE_POPOVER_ID)
  if (!popover) {
    popover = document.createElement('div')
    popover.id = IMAGE_POPOVER_ID
    popover.className = 'recording-image-popover'
    popover.hidden = true
    popover.setAttribute('role', 'menu')
    document.body.appendChild(popover)
  }
  if (!popover.dataset.hydrated) {
    popover.dataset.hydrated = 'true'
    const preventFocus = (event) => {
      event.preventDefault()
      event.stopPropagation()
    }
    popover.addEventListener('pointerdown', preventFocus)
    popover.addEventListener('mousedown', preventFocus)
    for (const spec of ACTION_SPECS) {
      if (spec.dividerBefore) {
        const divider = document.createElement('div')
        divider.className = 'recording-image-popover-divider'
        popover.appendChild(divider)
      }
      const btn = document.createElement('button')
      btn.type = 'button'
      btn.className = 'recording-image-popover-item'
      if (spec.primary) btn.classList.add('is-primary')
      if (spec.danger) btn.classList.add('is-danger')
      btn.dataset.action = spec.id
      btn.setAttribute('role', 'menuitem')

      const iconEl = document.createElement('span')
      iconEl.className = 'recording-image-popover-icon'
      iconEl.setAttribute('aria-hidden', 'true')
      iconEl.innerHTML = spec.icon

      const labelEl = document.createElement('span')
      labelEl.className = 'recording-image-popover-label'
      labelEl.textContent = spec.en

      btn.append(iconEl, labelEl)
      btn.addEventListener('click', (event) => {
        event.preventDefault()
        event.stopPropagation()
        const state = activePopoverState
        hideImageActionPopover()
        if (!state) return
        const at = state.getPos()
        if (typeof at === 'number') {
          state.post({ type: 'image-open', src: state.getSrc(), at, action: spec.id })
        }
      })
      popover.appendChild(btn)
    }
  }
  if (!globalDismissBound) {
    globalDismissBound = true
    document.addEventListener('pointerdown', (event) => {
      if (!activePopoverState) return
      const el = document.getElementById(IMAGE_POPOVER_ID)
      if (el && el.contains(event.target)) return
      if (activePopoverState.anchorEl && activePopoverState.anchorEl.contains(event.target)) return
      hideImageActionPopover()
    }, true)
    document.addEventListener('keydown', (event) => {
      if (event.key === 'Escape' && activePopoverState) {
        event.preventDefault()
        hideImageActionPopover()
      }
    }, true)
    window.addEventListener('scroll', () => {
      if (activePopoverState) hideImageActionPopover()
    }, { passive: true, capture: true })
    window.addEventListener('resize', () => {
      if (activePopoverState) hideImageActionPopover()
    }, { passive: true })
    window.addEventListener('blur', () => {
      if (activePopoverState) hideImageActionPopover()
    })
  }
  return popover
}

export function hideImageActionPopover() {
  activePopoverState = null
  const popover = document?.getElementById?.(IMAGE_POPOVER_ID)
  if (popover) {
    popover.hidden = true
    popover.dataset.open = 'false'
  }
}

function updatePopoverLabels(popover) {
  const zh = isZh()
  popover.setAttribute('aria-label', zh ? '图片操作' : 'Image Actions')
  for (const spec of ACTION_SPECS) {
    const btn = popover.querySelector(`[data-action="${spec.id}"]`)
    const label = btn?.querySelector('.recording-image-popover-label')
    if (label) label.textContent = zh ? spec.zh : spec.en
  }
}

function positionImagePopover(popover, anchorRect, point = null) {
  const vw = window.innerWidth || document.documentElement?.clientWidth || 800
  const vh = window.innerHeight || document.documentElement?.clientHeight || 600
  const pw = popover.offsetWidth || 196
  const ph = popover.offsetHeight || 226
  const margin = 10

  let left
  let top
  if (point && Number.isFinite(point.x) && Number.isFinite(point.y)) {
    left = Math.round(point.x)
    top = Math.round(point.y + 6)
    if (left + pw > vw - margin) {
      left = Math.round(point.x - pw)
    }
    if (top + ph > vh - margin) {
      top = Math.round(point.y - ph - 6)
    }
  } else {
    // Anchor right-aligned directly below the top-right image action trigger.
    const anchorRight = anchorRect?.right || vw - margin
    const anchorBottom = anchorRect?.bottom || margin
    const anchorTop = anchorRect?.top || margin
    left = Math.round(anchorRight - pw)
    top = Math.round(anchorBottom + 6)
    if (top + ph > vh - margin) {
      const above = Math.round(anchorTop - ph - 6)
      top = above >= margin ? above : Math.max(margin, vh - ph - margin)
    }
  }

  left = Math.max(margin, Math.min(vw - pw - margin, left))
  top = Math.max(margin, Math.min(vh - ph - margin, top))
  popover.style.left = `${left}px`
  popover.style.top = `${top}px`
}

function openImageActionPopover({ anchorEl, getPos, getSrc, post, point = null }) {
  const popover = ensureImagePopover()
  updatePopoverLabels(popover)
  const sameAnchor =
    activePopoverState &&
    activePopoverState.anchorEl === anchorEl &&
    !point &&
    !popover.hidden
  if (sameAnchor) {
    hideImageActionPopover()
    return false
  }
  activePopoverState = { anchorEl, getPos, getSrc, post }
  popover.hidden = false
  popover.dataset.open = 'true'
  const rect = anchorEl?.getBoundingClientRect?.() || {
    top: 24,
    bottom: 56,
    left: 240,
    right: 272,
    width: 32,
    height: 32,
  }
  positionImagePopover(popover, rect, point)
  return true
}

export function imageNodeView({ node, editor, getPos }, post) {
  let current = node
  let drag = null
  const dom = document.createElement('div')
  dom.className = 'recording-image-block'
  dom.contentEditable = 'false'

  const image = document.createElement('img')
  image.draggable = false

  const controls = document.createElement('div')
  controls.className = 'recording-image-controls'

  const recognizeBtn = document.createElement('button')
  recognizeBtn.className = 'recording-image-recognize'
  recognizeBtn.type = 'button'
  const recognizeIcon = document.createElement('span')
  recognizeIcon.className = 'recording-image-recognize-icon'
  recognizeIcon.setAttribute('aria-hidden', 'true')
  recognizeIcon.innerHTML = RECOGNIZE_CHIP_ICON
  const recognizeLabel = document.createElement('span')
  recognizeLabel.className = 'recording-image-recognize-label'
  recognizeBtn.append(recognizeIcon, recognizeLabel)

  const menu = document.createElement('button')
  menu.className = 'recording-image-menu'
  menu.type = 'button'
  menu.textContent = '⋯'

  controls.append(recognizeBtn, menu)

  const handle = document.createElement('button')
  handle.className = 'recording-image-resize'
  handle.type = 'button'
  handle.textContent = '↘'

  dom.append(image, controls, handle)

  function labels() {
    const zh = isZh()
    menu.title = menu.ariaLabel = zh ? '图片操作' : 'Image Actions'
    handle.title = handle.ariaLabel = zh ? '调整图片大小' : 'Resize Image'
    recognizeBtn.title = recognizeBtn.ariaLabel = zh
      ? '识别为文字/表格并替代图片'
      : 'Recognize as Text or Table'
    recognizeLabel.textContent = zh ? '识别' : 'OCR'
  }

  function maxWidth() {
    const style = window.getComputedStyle(editor.view.dom)
    return Math.max(
      48,
      editor.view.dom.clientWidth -
        (parseFloat(style.paddingLeft) || 0) -
        (parseFloat(style.paddingRight) || 0),
    )
  }

  function paint() {
    const nextSrc = current.attrs.src || ''
    if (image.getAttribute('src') !== nextSrc) image.src = nextSrc
    const nextAlt = current.attrs.alt || ''
    if (image.alt !== nextAlt) image.alt = nextAlt
    if (
      current.attrs.vaultSrc &&
      image.getAttribute('data-vault-src') !== current.attrs.vaultSrc
    ) {
      image.setAttribute('data-vault-src', current.attrs.vaultSrc)
    }
    const width = Number(current.attrs.displayWidth)
    const nextWidth = width > 0 ? `${width}px` : 'fit-content'
    if (dom.style.width !== nextWidth) dom.style.width = nextWidth
    const compact = width > 0 && width < 180
    dom.classList.toggle('recording-image-compact', compact)
    labels()
  }

  function select() {
    const at = getPos()
    if (typeof at === 'number') editor.commands.setNodeSelection(at)
    labels()
  }

  function action(event, name) {
    event.preventDefault()
    event.stopPropagation()
    hideImageActionPopover()
    const at = getPos()
    if (typeof at === 'number') {
      post({ type: 'image-open', src: current.attrs.vaultSrc, at, action: name })
    }
  }

  function openMenu(event, { atPointer = false } = {}) {
    event.preventDefault()
    event.stopPropagation()
    select()
    const point =
      atPointer && Number.isFinite(event.clientX) && Number.isFinite(event.clientY)
        ? { x: event.clientX, y: event.clientY }
        : null
    const opened = openImageActionPopover({
      anchorEl: menu,
      getPos,
      getSrc: () => current.attrs.vaultSrc,
      post,
      point,
    })
    if (opened) {
      const at = getPos()
      if (typeof at === 'number') {
        // Notify host that the in-place anchored popover menu is open.
        post({ type: 'image-open', src: current.attrs.vaultSrc, at, action: 'menu' })
      }
    }
  }

  image.addEventListener('click', (event) => {
    event.stopPropagation()
    hideImageActionPopover()
    select()
  })
  image.addEventListener('dblclick', (event) => action(event, 'view'))
  image.addEventListener('contextmenu', (event) => openMenu(event, { atPointer: true }))
  recognizeBtn.addEventListener('pointerdown', (event) => {
    event.preventDefault()
    event.stopPropagation()
  })
  recognizeBtn.addEventListener('click', (event) => action(event, 'recognize'))
  menu.addEventListener('pointerdown', (event) => {
    event.preventDefault()
    event.stopPropagation()
  })
  menu.addEventListener('click', (event) => openMenu(event))

  function commit(width) {
    const at = getPos()
    if (typeof at !== 'number') return
    const value = Math.round(Math.max(48, Math.min(maxWidth(), width)))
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
    hideImageActionPopover()
    select()
    const rect = dom.getBoundingClientRect()
    drag = {
      id: event.pointerId,
      x: event.clientX,
      y: event.clientY,
      width: rect.width,
      ratio: rect.height > 0 ? rect.width / rect.height : 1,
    }
    handle.setPointerCapture?.(event.pointerId)
  })
  handle.addEventListener('pointermove', (event) => {
    if (!drag || event.pointerId !== drag.id) return
    event.preventDefault()
    event.stopPropagation()
    // DOM-only preview: one editor transaction and save when the drag ends.
    const dx = event.clientX - drag.x
    const dy = (event.clientY - drag.y) * drag.ratio
    const delta = Math.abs(dx) >= Math.abs(dy) ? dx : dy
    dom.style.width = `${Math.max(48, Math.min(maxWidth(), drag.width + delta))}px`
  })
  handle.addEventListener('pointerup', (event) => {
    if (!drag || event.pointerId !== drag.id) return
    event.preventDefault()
    event.stopPropagation()
    const width = parseFloat(dom.style.width)
    drag = null
    handle.releasePointerCapture?.(event.pointerId)
    commit(width)
  })
  handle.addEventListener('pointercancel', () => {
    drag = null
    paint()
  })
  handle.addEventListener('keydown', (event) => {
    if (!['ArrowLeft', 'ArrowRight'].includes(event.key)) return
    event.preventDefault()
    event.stopPropagation()
    commit(dom.getBoundingClientRect().width + (event.key === 'ArrowRight' ? 16 : -16))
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
      if (activePopoverState?.anchorEl === menu) hideImageActionPopover()
    },
    destroy() {
      if (activePopoverState?.anchorEl === menu) hideImageActionPopover()
    },
    stopEvent(event) {
      return (
        event.target === handle ||
        controls.contains(event.target) ||
        Boolean(drag)
      )
    },
    ignoreMutation() {
      return true
    },
  }
}
