const TABLE_SEPARATOR_RE = /^\s*\|?\s*:?-{1,}:?\s*(\|\s*:?-{1,}:?\s*)+\|?\s*$/
const HEADING_RE = /^(#{1,6})\s+(.+?)\s*$/
const LIST_LINE_RE = /^([ \t]*)(?:([-*+])|(\d+[.)]))\s+(?:\[([ xX])\]\s+)?(.*)$/
const DIVIDER_RE = /^\s*(?:---+|\*\*\*+|___+)\s*$/
const FENCE_RE = /^\s*(```+|~~~+)\s*([^\s`~]*)\s*$/

function escapeHtml(text) {
  return String(text)
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
}

function sanitizeHref(raw) {
  const href = String(raw || '').trim()
  if (/^(https?:|mailto:)/i.test(href)) return href
  return ''
}

function renderInline(text) {
  const src = String(text ?? '')
  if (!src) return ''
  // Protect inline code spans first so ** or * inside code are untouched.
  const codeTokens = []
  let tokenized = src.replace(/`([^`\n]+)`/g, (_m, inner) => {
    const idx = codeTokens.length
    codeTokens.push(`<code>${escapeHtml(inner)}</code>`)
    return `\u0000CODE${idx}\u0000`
  })

  // Extract markdown links [label](url) before escaping.
  const linkTokens = []
  tokenized = tokenized.replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, (m, label, url) => {
    const safe = sanitizeHref(url)
    if (!safe) return m
    const idx = linkTokens.length
    linkTokens.push(`<a href="${escapeHtml(safe)}">${renderInlineFormatting(escapeHtml(label))}</a>`)
    return `\u0000LINK${idx}\u0000`
  })

  let out = renderInlineFormatting(escapeHtml(tokenized))
  out = out.replace(/\u0000LINK(\d+)\u0000/g, (_m, i) => linkTokens[Number(i)] ?? '')
  out = out.replace(/\u0000CODE(\d+)\u0000/g, (_m, i) => codeTokens[Number(i)] ?? '')
  return out
}

function renderInlineFormatting(escaped) {
  return escaped
    .replace(/\*\*(.+?)\*\*/g, '<strong>$1</strong>')
    .replace(/__(.+?)__/g, '<strong>$1</strong>')
    .replace(/~~(.+?)~~/g, '<s>$1</s>')
    .replace(/(^|[^\w*])\*([^*\n]+)\*(?!\*)/g, '$1<em>$2</em>')
}

function splitTableRow(line) {
  let row = String(line).trim()
  if (row.startsWith('|')) row = row.slice(1)
  if (row.endsWith('|')) {
    let backslashes = 0
    for (let i = row.length - 2; i >= 0 && row[i] === '\\'; i--) {
      backslashes++
    }
    if (backslashes % 2 === 0) row = row.slice(0, -1)
  }
  const cells = []
  let current = ''
  let codeTicks = 0
  for (let i = 0; i < row.length; i++) {
    const ch = row[i]
    if (ch === '\\' && i + 1 < row.length && (row[i + 1] === '|' || row[i + 1] === '\\')) {
      current += row[++i]
      continue
    }
    if (ch === '`') {
      let count = 1
      while (i + 1 < row.length && row[i + 1] === '`') {
        count++
        i++
      }
      if (codeTicks === 0) codeTicks = count
      else if (codeTicks === count) codeTicks = 0
      current += '`'.repeat(count)
      continue
    }
    if (ch === '|' && codeTicks === 0) {
      cells.push(current.trim())
      current = ''
      continue
    }
    current += ch
  }
  cells.push(current.trim())
  return cells
}

function isTableStart(lines, index) {
  if (index + 1 >= lines.length) return false
  if (!lines[index].includes('|')) return false
  return TABLE_SEPARATOR_RE.test(lines[index + 1])
}

function stripYamlFrontmatter(source) {
  const normalized = source.replace(/\r\n?/g, '\n')
  if (!normalized.startsWith('---\n')) return normalized
  const endIdx = normalized.indexOf('\n---\n', 4)
  if (endIdx < 0) return normalized
  const body = normalized.slice(endIdx + 5)
  return body
}

export function looksLikeMarkdown(text) {
  if (!text || typeof text !== 'string') return false
  const normalized = stripYamlFrontmatter(text).trim()
  if (!normalized) return false
  const lines = normalized.split('\n')

  for (let i = 0; i < lines.length; i++) {
    const line = lines[i]
    if (isTableStart(lines, i)) return true
    if (HEADING_RE.test(line.trim())) return true
    if (FENCE_RE.test(line)) return true
    if (/^\s*(?:[-*+]|\d+[.)])\s+\[[ xX]\]\s+/.test(line)) return true
    if (LIST_LINE_RE.test(line)) return true
    if (/^\s*>\s*\S/.test(line)) return true
  }

  // Only trigger inline-only markdown if paired with strong markdown signals.
  if (/\*\*[^*\n]+\*\*/.test(normalized) || /\[[^\]]+\]\(https?:\/\/[^)\s]+\)/.test(normalized)) {
    return true
  }
  return false
}

function buildListHtml(items) {
  // Tree builder based on indentation.
  const root = { children: [] }
  const stack = [{ indent: -1, node: root }]

  for (const item of items) {
    while (stack.length > 1 && stack[stack.length - 1].indent >= item.indent) {
      stack.pop()
    }
    const parent = stack[stack.length - 1].node
    const node = { ...item, children: [] }
    parent.children.push(node)
    stack.push({ indent: item.indent, node })
  }

  function renderGroup(nodes) {
    if (!nodes.length) return ''
    let html = ''
    let idx = 0
    while (idx < nodes.length) {
      const kind = nodes[idx].kind
      const group = []
      while (idx < nodes.length && nodes[idx].kind === kind) {
        group.push(nodes[idx])
        idx++
      }
      const openTag = kind === 'task' ? '<ul data-type="taskList">' : kind === 'ordered' ? '<ol>' : '<ul>'
      const closeTag = kind === 'ordered' ? '</ol>' : '</ul>'
      html += openTag
      for (const n of group) {
        const sub = renderGroup(n.children)
        const textHtml = renderInline(n.text)
        if (kind === 'task') {
          const checkedAttr = n.checked ? 'true' : 'false'
          const inputAttr = n.checked ? '<input type="checkbox" checked="checked">' : '<input type="checkbox">'
          html += `<li data-type="taskItem" data-checked="${checkedAttr}"><label>${inputAttr}<span></span></label><div><p>${textHtml}</p>${sub}</div></li>`
        } else {
          html += `<li><p>${textHtml}</p>${sub}</li>`
        }
      }
      html += closeTag
    }
    return html
  }

  return renderGroup(root.children)
}

function renderCellContent(rawCell) {
  const parts = String(rawCell).split(/<br\s*\/?>/i)
  return parts.map(part => renderInline(part.trim())).join('<br>')
}

export function markdownToEditorHtml(source) {
  const clean = stripYamlFrontmatter(String(source ?? ''))
  const lines = clean.split('\n')
  const blocks = []
  let i = 0

  while (i < lines.length) {
    const line = lines[i]
    const trimmed = line.trim()
    if (!trimmed) {
      i++
      continue
    }

    const fenceMatch = FENCE_RE.exec(line)
    if (fenceMatch) {
      const marker = fenceMatch[1]
      const lang = (fenceMatch[2] || '').trim()
      const codeLines = []
      i++
      while (i < lines.length) {
        if (lines[i].trim().startsWith(marker) && lines[i].trim() === marker) {
          i++
          break
        }
        codeLines.push(lines[i])
        i++
      }
      const cls = lang ? ` class="language-${escapeHtml(lang)}"` : ''
      blocks.push(`<pre><code${cls}>${escapeHtml(codeLines.join('\n'))}</code></pre>`)
      continue
    }

    const hMatch = HEADING_RE.exec(trimmed)
    if (hMatch) {
      const level = Math.min(3, Math.max(1, hMatch[1].length))
      blocks.push(`<h${level}>${renderInline(hMatch[2])}</h${level}>`)
      i++
      continue
    }

    if (DIVIDER_RE.test(trimmed)) {
      blocks.push('<hr>')
      i++
      continue
    }

    if (isTableStart(lines, i)) {
      const rows = [splitTableRow(lines[i])]
      i += 2
      while (i < lines.length) {
        const cur = lines[i]
        const curTrim = cur.trim()
        if (!curTrim || !cur.includes('|')) break
        if (DIVIDER_RE.test(curTrim) || HEADING_RE.test(curTrim) || LIST_LINE_RE.test(cur) || FENCE_RE.test(cur)) {
          break
        }
        rows.push(splitTableRow(cur))
        i++
      }
      const width = rows.reduce((max, r) => Math.max(max, r.length), 0)
      let tableHtml = '<table><tbody>'
      for (let r = 0; r < rows.length; r++) {
        const tag = r === 0 ? 'th' : 'td'
        const cells = rows[r]
        tableHtml += '<tr>'
        for (let c = 0; c < width; c++) {
          const val = c < cells.length ? cells[c] : ''
          tableHtml += `<${tag}><p>${renderCellContent(val)}</p></${tag}>`
        }
        tableHtml += '</tr>'
      }
      tableHtml += '</tbody></table>'
      blocks.push(tableHtml)
      continue
    }

    if (LIST_LINE_RE.test(line)) {
      const items = []
      while (i < lines.length) {
        const m = LIST_LINE_RE.exec(lines[i])
        if (!m) break
        const indent = m[1].replaceAll('\t', '  ').length
        const isOrdered = Boolean(m[3])
        const check = m[4]
        const content = m[5] ?? ''
        const kind = check !== undefined ? 'task' : isOrdered ? 'ordered' : 'bullet'
        items.push({
          indent,
          kind,
          checked: check === 'x' || check === 'X',
          text: content.trim(),
        })
        i++
      }
      blocks.push(buildListHtml(items))
      continue
    }

    if (trimmed.startsWith('>')) {
      const quoteLines = []
      while (i < lines.length && lines[i].trim().startsWith('>')) {
        quoteLines.push(lines[i].trim().replace(/^>\s?/, ''))
        i++
      }
      blocks.push(`<blockquote><p>${quoteLines.map(renderInline).join('<br>')}</p></blockquote>`)
      continue
    }

    const paraLines = [trimmed]
    i++
    while (i < lines.length) {
      const next = lines[i]
      const nextTrim = next.trim()
      if (
        !nextTrim ||
        HEADING_RE.test(nextTrim) ||
        DIVIDER_RE.test(nextTrim) ||
        LIST_LINE_RE.test(next) ||
        nextTrim.startsWith('>') ||
        FENCE_RE.test(next) ||
        isTableStart(lines, i)
      ) {
        break
      }
      paraLines.push(nextTrim)
      i++
    }
    blocks.push(`<p>${paraLines.map(renderInline).join('<br>')}</p>`)
  }

  return blocks.length ? blocks.join('') : '<p></p>'
}

function cellTextToParagraphsHtml(cell) {
  // Flatten nested blocks (ul/ol/blockquote/pre/table/img) that TipTap/html_codec disallow inside cells.
  const lines = []
  const blockTags = new Set(['p', 'div', 'li', 'blockquote', 'pre', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6'])
  function walk(node) {
    if (node.nodeType === 3) {
      const val = node.nodeValue ?? ''
      if (val) {
        if (lines.length === 0) lines.push('')
        lines[lines.length - 1] += escapeHtml(val)
      }
      return
    }
    if (node.nodeType !== 1) return
    const tag = node.tagName.toLowerCase()
    if (tag === 'img' || tag === 'script' || tag === 'style') return
    if (tag === 'br') {
      lines.push('')
      return
    }
    if (tag === 'strong' || tag === 'b') {
      if (lines.length === 0) lines.push('')
      const inner = []
      for (const child of node.childNodes) {
        if (child.nodeType === 3) inner.push(escapeHtml(child.nodeValue ?? ''))
        else inner.push(escapeHtml(child.textContent ?? ''))
      }
      lines[lines.length - 1] += `<strong>${inner.join('')}</strong>`
      return
    }
    if (tag === 'em' || tag === 'i') {
      if (lines.length === 0) lines.push('')
      lines[lines.length - 1] += `<em>${escapeHtml(node.textContent ?? '')}</em>`
      return
    }
    if (tag === 'code') {
      if (lines.length === 0) lines.push('')
      lines[lines.length - 1] += `<code>${escapeHtml(node.textContent ?? '')}</code>`
      return
    }
    if (tag === 'a') {
      const safe = sanitizeHref(node.getAttribute('href'))
      if (safe) {
        if (lines.length === 0) lines.push('')
        lines[lines.length - 1] += `<a href="${escapeHtml(safe)}">${escapeHtml(node.textContent ?? '')}</a>`
        return
      }
    }
    if (blockTags.has(tag)) {
      if (lines.length > 0 && lines[lines.length - 1].trim() !== '') {
        lines.push('')
      }
      for (const child of node.childNodes) walk(child)
      lines.push('')
      return
    }
    for (const child of node.childNodes) walk(child)
  }

  for (const child of cell.childNodes) walk(child)
  const cleaned = lines.map(l => l.trim()).filter((l, idx, arr) => l.length > 0 || (idx > 0 && idx < arr.length - 1))
  return `<p>${cleaned.join('<br>')}</p>`
}

/**
 * Sanitizes clipboard HTML containing <table> elements so cells never contain
 * nested lists/tables/images that would fail TipTap or html_codec validation.
 */
export function sanitizePastedHtmlTables(html) {
  if (!html || typeof html !== 'string' || !/<table\b/i.test(html)) {
    return { changed: false, html }
  }
  const parser = new window.DOMParser()
  const doc = parser.parseFromString(html, 'text/html')
  const tables = Array.from(doc.body.querySelectorAll('table'))
  if (!tables.length) return { changed: false, html }

  let changed = false
  for (const table of tables) {
    // Only process outermost tables (nested ones will be flattened inside their parent cell).
    if (table.parentElement?.closest('table')) continue
    const trs = Array.from(table.querySelectorAll('tr')).filter(tr => tr.closest('table') === table)
    if (!trs.length) {
      table.remove()
      changed = true
      continue
    }
    const parsedRows = trs.map(tr => {
      const isHeader = Boolean(tr.closest('thead')) || Array.from(tr.children).some(c => c.tagName.toLowerCase() === 'th')
      const cells = Array.from(tr.children).filter(c => ['td', 'th'].includes(c.tagName.toLowerCase()))
      return {
        isHeader,
        cells: cells.map(c => cellTextToParagraphsHtml(c)),
      }
    }).filter(r => r.cells.length > 0)

    if (!parsedRows.length) {
      table.remove()
      changed = true
      continue
    }

    const width = parsedRows.reduce((m, r) => Math.max(m, r.cells.length), 0)
    const cleanTable = doc.createElement('table')
    const tbody = doc.createElement('tbody')
    for (let r = 0; r < parsedRows.length; r++) {
      const row = parsedRows[r]
      const tr = doc.createElement('tr')
      const tag = (r === 0 && row.isHeader) ? 'th' : 'td'
      for (let c = 0; c < width; c++) {
        const cell = doc.createElement(tag)
        cell.innerHTML = c < row.cells.length ? row.cells[c] : '<p></p>'
        tr.appendChild(cell)
      }
      tbody.appendChild(tr)
    }
    cleanTable.appendChild(tbody)
    table.replaceWith(cleanTable)
    changed = true
  }

  return { changed, html: doc.body.innerHTML }
}
