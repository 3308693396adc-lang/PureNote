const CONTEXT_MENU_ID = 'recording-context-menu'

const ICONS = {
  annotate:
    '<svg viewBox="0 0 24 24" width="15" height="15" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z"></path><path d="M12 7v6M9 10h6"></path></svg>',
  viewComment:
    '<svg viewBox="0 0 24 24" width="15" height="15" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z"></path><path d="M8 10h8"></path></svg>',
  translate:
    '<svg viewBox="0 0 24 24" width="15" height="15" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m5 8 6 6"></path><path d="m4 14 6-6 2-3"></path><path d="M2 5h12"></path><path d="M7 2h1"></path><path d="m22 22-5-10-5 10"></path><path d="M14 18h6"></path></svg>',
  cut:
    '<svg viewBox="0 0 24 24" width="15" height="15" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="6" cy="6" r="3"></circle><path d="M8.12 8.12 12 12"></path><path d="M20 4 8.12 15.88"></path><circle cx="6" cy="18" r="3"></circle><path d="M14.8 14.8 20 20"></path></svg>',
  copy:
    '<svg viewBox="0 0 24 24" width="15" height="15" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="9" y="9" width="13" height="13" rx="2"></rect><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"></path></svg>',
  paste:
    '<svg viewBox="0 0 24 24" width="15" height="15" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect width="8" height="4" x="8" y="2" rx="1" ry="1"></rect><path d="M16 4h2a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h2"></path></svg>',
  selectAll:
    '<svg viewBox="0 0 24 24" width="15" height="15" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="3" width="18" height="18" rx="2" stroke-dasharray="3 2"></rect><path d="M8 9h8M8 13h8M8 17h5"></path></svg>',
  textColor:
    '<svg viewBox="0 0 24 24" width="15" height="15" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M4 20h16"></path><path d="m6 16 6-12 6 12"></path><path d="M8.5 11h7"></path></svg>',
  highlight:
    '<svg viewBox="0 0 24 24" width="15" height="15" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m9 11-6 6v3h9l3-3"></path><path d="m22 12-4.6 4.6a2 2 0 0 1-2.8 0l-5.2-5.2a2 2 0 0 1 0-2.8L14 4"></path></svg>',
  more:
    '<svg viewBox="0 0 24 24" width="16" height="16" fill="currentColor"><circle cx="12" cy="5.5" r="1.75"></circle><circle cx="12" cy="12" r="1.75"></circle><circle cx="12" cy="18.5" r="1.75"></circle></svg>',
  back:
    '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><path d="m15 18-6-6 6-6"></path></svg>',
}

let activeMenuHandler = null
let globalBound = false

function ensureContextMenu() {
  let menu = document?.getElementById?.(CONTEXT_MENU_ID)
  if (!menu && document?.body) {
    menu = document.createElement('div')
    menu.id = CONTEXT_MENU_ID
    menu.className = 'recording-context-menu'
    menu.hidden = true
    menu.setAttribute('role', 'menu')
    document.body.appendChild(menu)
  }
  if (!menu) return null
  if (!menu.dataset.hydrated) {
    menu.dataset.hydrated = 'true'
    const preventFocus = (event) => {
      event.preventDefault()
      event.stopPropagation()
    }
    menu.addEventListener('pointerdown', preventFocus)
    menu.addEventListener('mousedown', preventFocus)
    menu.addEventListener('touchstart', (event) => {
      event.stopPropagation()
    }, { passive: true })
    menu.addEventListener('contextmenu', preventFocus)
  }
  if (!globalBound && document) {
    globalBound = true
    const closeIfOutside = (event) => {
      if (!activeMenuHandler) return
      const el = document.getElementById(CONTEXT_MENU_ID)
      const target = event?.target
      if (el && target && typeof target.nodeType === 'number' && el.contains(target)) return
      hideContextMenu()
    }
    document.addEventListener('pointerdown', closeIfOutside, true)
    document.addEventListener('touchstart', closeIfOutside, { passive: true, capture: true })
    document.addEventListener('keydown', (event) => {
      if (event.key === 'Escape' && activeMenuHandler) {
        event.preventDefault()
        event.stopPropagation()
        hideContextMenu()
      }
    }, true)
    window.addEventListener('scroll', () => {
      if (activeMenuHandler) hideContextMenu()
    }, { passive: true, capture: true })
    window.addEventListener('resize', () => {
      if (activeMenuHandler) hideContextMenu()
    }, { passive: true })
    if (window.visualViewport && typeof window.visualViewport.addEventListener === 'function') {
      window.visualViewport.addEventListener('resize', () => {
        if (activeMenuHandler) hideContextMenu()
      }, { passive: true })
    }
    window.addEventListener('blur', () => {
      if (activeMenuHandler) hideContextMenu()
    })
  }
  return menu
}

export function hideContextMenu() {
  activeMenuHandler = null
  const menu = document?.getElementById?.(CONTEXT_MENU_ID)
  if (menu) {
    menu.hidden = true
    menu.dataset.open = 'false'
    menu.dataset.touch = 'false'
    menu.dataset.layout = 'vertical'
    menu.dataset.page = 'primary'
  }
}

export function isContextMenuOpen() {
  const menu = document?.getElementById?.(CONTEXT_MENU_ID)
  return Boolean(menu && !menu.hidden && menu.dataset.open === 'true')
}

function positionMenu(menu, { x, y, anchorRect, layout, touchMode }) {
  const isPill = layout === 'pill'
  const mw = menu.offsetWidth || (isPill ? 280 : (touchMode ? 184 : 196))
  const mh = menu.offsetHeight || (isPill ? 44 : 240)
  const vw = window.innerWidth || document.documentElement?.clientWidth || 800
  const layoutVh = window.innerHeight || document.documentElement?.clientHeight || 600
  const vvVh = window.visualViewport && typeof window.visualViewport.height === 'number' && window.visualViewport.height > 0
    ? Math.round(window.visualViewport.height)
    : layoutVh
  const vh = Math.min(layoutVh, vvVh)
  const pad = 10

  let left
  let top
  if (anchorRect && Number.isFinite(anchorRect.top) && Number.isFinite(anchorRect.bottom)) {
    const centerX = (Number.isFinite(anchorRect.left) ? anchorRect.left : 0) +
      Math.max(0, Number.isFinite(anchorRect.width) ? anchorRect.width : 0) / 2
    left = Math.max(pad, Math.min(vw - mw - pad, Math.round(centerX - mw / 2)))
    if (isPill) {
      // System-style floating pill always sits cleanly ABOVE the selection so it
      // never blocks the highlighted text or the two teardrop handles below.
      const aboveTop = Math.round(anchorRect.top - mh - 12)
      const belowTop = Math.round(anchorRect.bottom + 48)
      if (aboveTop >= pad) {
        top = aboveTop
      } else if (belowTop + mh <= vh - pad) {
        top = belowTop
      } else {
        top = Math.max(pad, Math.min(Math.max(pad, vh - mh - pad), aboveTop))
      }
    } else {
      const handleClearance = touchMode ? 44 : 10
      const belowTop = Math.round(anchorRect.bottom + handleClearance)
      const aboveTop = Math.round(anchorRect.top - mh - 12)
      if (belowTop + mh <= vh - pad) {
        top = belowTop
      } else if (aboveTop >= pad) {
        top = aboveTop
      } else {
        const spaceBelow = Math.max(0, vh - pad - belowTop)
        const spaceAbove = Math.max(0, anchorRect.top - 12 - pad)
        const preferred = spaceBelow >= spaceAbove ? belowTop : aboveTop
        top = Math.max(pad, Math.min(Math.max(pad, vh - mh - pad), preferred))
      }
    }
  } else {
    const rawX = Number.isFinite(x) ? x : 16
    const rawY = Number.isFinite(y) ? y : 16
    left = Math.max(pad, Math.min(vw - mw - pad, Math.round(rawX)))
    top = Math.max(pad, Math.min(vh - mh - pad, Math.round(rawY)))
  }
  menu.style.left = `${left}px`
  menu.style.top = `${top}px`
}

export function showContextMenu({
  x,
  y,
  anchorRect = null,
  ariaLabel,
  items,
  onAction,
  showShortcuts = true,
  touchMode = false,
  layout = 'vertical',
}) {
  const menu = ensureContextMenu()
  if (!menu || !Array.isArray(items) || !items.length) {
    hideContextMenu()
    return false
  }
  const isPill = layout === 'pill'
  if (ariaLabel) menu.setAttribute('aria-label', ariaLabel)
  menu.dataset.touch = touchMode ? 'true' : 'false'
  menu.dataset.layout = isPill ? 'pill' : 'vertical'
  activeMenuHandler = onAction

  if (isPill) {
    const actionItems = items.filter((item) => !item.divider)
    const primaryOrder = ['annotate', 'translate', 'text-color', 'highlight', 'copy']
    const primaryItems = []
    const secondaryItems = []
    for (const id of primaryOrder) {
      const match = actionItems.find((item) => item.id === id)
      if (match) primaryItems.push(match)
    }
    const primaryIds = new Set(primaryItems.map((item) => item.id))
    for (const item of actionItems) {
      if (!primaryIds.has(item.id)) secondaryItems.push(item)
    }

    const renderPillPage = (page) => {
      menu.innerHTML = ''
      menu.dataset.page = page
      const list = page === 'more' ? secondaryItems : primaryItems

      if (page === 'more') {
        const backBtn = document.createElement('button')
        backBtn.type = 'button'
        backBtn.className = 'recording-pill-item recording-pill-icon-only'
        backBtn.dataset.action = 'pill-back'
        backBtn.setAttribute('aria-label', '返回')
        backBtn.innerHTML = ICONS.back
        backBtn.addEventListener('click', (event) => {
          event.preventDefault()
          event.stopPropagation()
          renderPillPage('primary')
          positionMenu(menu, { x, y, anchorRect, layout, touchMode })
        })
        menu.appendChild(backBtn)
      }

      for (const item of list) {
        const btn = document.createElement('button')
        btn.type = 'button'
        btn.className = 'recording-pill-item'
        if (item.primary) btn.classList.add('is-primary')
        if (item.accent === 'amber') btn.classList.add('is-amber')
        btn.dataset.action = item.id
        btn.setAttribute('role', 'menuitem')
        btn.textContent = item.pillLabel || item.label
        btn.addEventListener('click', (event) => {
          event.preventDefault()
          event.stopPropagation()
          const handler = activeMenuHandler
          hideContextMenu()
          if (typeof handler === 'function') handler(item.id)
        })
        menu.appendChild(btn)
      }

      if (page === 'primary' && secondaryItems.length > 0) {
        const moreBtn = document.createElement('button')
        moreBtn.type = 'button'
        moreBtn.className = 'recording-pill-item recording-pill-icon-only'
        moreBtn.dataset.action = 'pill-more'
        moreBtn.setAttribute('aria-label', '更多')
        moreBtn.innerHTML = ICONS.more
        moreBtn.addEventListener('click', (event) => {
          event.preventDefault()
          event.stopPropagation()
          renderPillPage('more')
          positionMenu(menu, { x, y, anchorRect, layout, touchMode })
        })
        menu.appendChild(moreBtn)
      }
    }

    renderPillPage('primary')
    menu.hidden = false
    menu.dataset.open = 'true'
    positionMenu(menu, { x, y, anchorRect, layout, touchMode })
    return true
  }

  menu.innerHTML = ''
  menu.dataset.page = 'vertical'

  for (const item of items) {
    if (item.divider) {
      const divider = document.createElement('div')
      divider.className = 'recording-image-popover-divider'
      menu.appendChild(divider)
      continue
    }
    const btn = document.createElement('button')
    btn.type = 'button'
    btn.className = 'recording-image-popover-item'
    if (item.primary) btn.classList.add('is-primary')
    if (item.accent === 'amber') btn.classList.add('is-amber')
    btn.dataset.action = item.id
    btn.setAttribute('role', 'menuitem')

    const iconEl = document.createElement('span')
    iconEl.className = 'recording-image-popover-icon'
    iconEl.setAttribute('aria-hidden', 'true')
    iconEl.innerHTML = ICONS[item.icon] || ''

    const labelEl = document.createElement('span')
    labelEl.className = 'recording-image-popover-label'
    labelEl.textContent = item.label

    btn.append(iconEl, labelEl)

    if (showShortcuts && item.shortcut) {
      const hintEl = document.createElement('span')
      hintEl.className = 'recording-context-menu-shortcut'
      hintEl.textContent = item.shortcut
      btn.appendChild(hintEl)
    }

    btn.addEventListener('click', (event) => {
      event.preventDefault()
      event.stopPropagation()
      const handler = activeMenuHandler
      hideContextMenu()
      if (typeof handler === 'function') handler(item.id)
    })
    menu.appendChild(btn)
  }

  menu.hidden = false
  menu.dataset.open = 'true'
  positionMenu(menu, { x, y, anchorRect, layout, touchMode })
  return true
}
