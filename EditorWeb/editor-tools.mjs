import { Fragment, Slice } from '@milkdown/kit/prose/model'
import { NodeSelection, TextSelection } from '@milkdown/kit/prose/state'
import { addRowAfter, goToNextCell, handlePaste as pasteTable, isInTable } from '@milkdown/kit/prose/tables'
import { undoInputRule } from '@milkdown/kit/prose/inputrules'
import { findWrapping } from '@milkdown/kit/prose/transform'
import { calloutTypes } from './technical-markdown.mjs'

export function installEditorTools({ view, post, commit, canEdit }) {
  const root = document.getElementById('document')
  const find = document.getElementById('find-panel')
  const query = document.getElementById('find-query')
  const replacement = document.getElementById('find-replacement')
  const count = document.getElementById('find-count')
  const dialog = document.getElementById('object-dialog')
  const form = dialog.querySelector('form')
  const filePicker = document.getElementById('image-picker')
  const status = document.getElementById('visual-status')
  const quickMenu = document.getElementById('quick-insert')
  const quickActions = [
    ['link', '链接', 'link'], ['image', '图片', 'image'], ['code-block', '代码块', 'code'],
    ['inline-math', '行内公式', 'math inline'], ['block-math', '独立公式', 'math block'],
    ['callout', '提示框', 'callout note'],
  ]
  const imports = new Map()
  let imageDestination = null
  let importSequence = 0
  let currentMatch = -1
  let noticeTimer
  let quickStart = null
  let quickIndex = 0

  function notice(message) {
    status.textContent = message
    status.hidden = false
    clearTimeout(noticeTimer)
    noticeTimer = setTimeout(() => { status.hidden = true }, 4600)
  }

  function update(transaction) {
    const editor = view()
    editor.dispatch(transaction)
    editor.focus()
    commit()
  }

  function field(label, value = '', multiline = false) {
    const wrapper = document.createElement('label')
    wrapper.textContent = label
    const input = document.createElement(multiline ? 'textarea' : 'input')
    input.value = value
    wrapper.append(input)
    form.querySelector('.object-fields').append(wrapper)
    return input
  }

  function show(title, fill) {
    form.querySelector('h2').textContent = title
    form.querySelector('.object-fields').replaceChildren()
    form.querySelector('.object-actions').replaceChildren()
    const submit = fill()
    form.onsubmit = event => {
      event.preventDefault()
      if (event.submitter?.value === 'cancel' || !canEdit()) { dialog.close(); return }
      if (submit() === false) return
      dialog.close()
      view()?.focus()
    }
    dialog.showModal()
    form.querySelector('input, textarea')?.focus()
  }

  function button(label, action) {
    const control = document.createElement('button')
    control.type = 'button'
    control.textContent = label
    control.addEventListener('click', action)
    form.querySelector('.object-actions').append(control)
  }

  function selectedNode(name) {
    const state = view().state
    const { selection } = state
    if (selection.node?.type.name === name) return { node: selection.node, position: selection.from }
    for (let depth = selection.$head.depth; depth > 0; depth--) {
      const node = selection.$head.node(depth)
      if (node.type.name === name) return { node, position: selection.$head.before(depth) }
    }
    return null
  }

  function openTarget(target, kind) {
    if (!target) return
    if (target.startsWith('#') && kind !== 'wiki') {
      const heading = document.getElementById(target.slice(1))
      if (!heading) { notice('找不到对应标题'); return }
      heading.scrollIntoView({ block: 'center' })
      return
    }
    post({ type: 'openLink', target, kind })
  }

  function link() {
    const { state } = view()
    const { selection, schema, doc } = state
    const type = schema.marks.link
    let { from, to } = selection
    const $from = selection.$from
    const mark = type.isInSet($from.nodeAfter?.marks ?? []) || type.isInSet($from.nodeBefore?.marks ?? [])
    if (mark && selection.$to.sameParent($from)) {
      const left = $from.start()
      const runs = []
      $from.parent.forEach((node, offset) => {
        if (!mark.isInSet(node.marks)) return
        const last = runs.at(-1)
        if (last?.to === left + offset) last.to += node.nodeSize
        else runs.push({ from: left + offset, to: left + offset + node.nodeSize })
      })
      const run = runs.find(value => from >= value.from && to <= value.to)
      if (run) ({ from, to } = run)
    }
    const original = doc.textBetween(from, to)
    show(mark ? '编辑链接' : '插入链接', () => {
      const address = field('链接地址', mark?.attrs.href)
      const label = field('显示文字', original)
      if (mark) {
        button('打开链接', () => openTarget(address.value.trim(), 'link'))
        button('移除链接', () => {
          if (!canEdit()) return
          dialog.close()
          update(view().state.tr.removeMark(from, to, type))
        })
      }
      return () => {
        const href = address.value.trim()
        if (!href || /^(?:javascript|data|vbscript):/i.test(href)) { address.focus(); return false }
        const text = label.value || original || href
        const tr = view().state.tr
        if (text !== original || from === to) tr.insertText(text, from, to)
        tr.removeMark(from, from + text.length, type)
        tr.addMark(from, from + text.length, type.create({ href, title: mark?.attrs.title ?? null }))
        update(tr)
      }
    })
  }

  function insertImage(attrs, destination) {
    const state = view().state
    const { from, to } = destination
    const { image: imageType, paragraph } = state.schema.nodes
    if (destination.replace && state.doc.nodeAt(from)?.type === imageType) {
      update(state.tr.setNodeMarkup(from, imageType, attrs))
      return
    }
    const image = imageType.create(attrs)
    const $to = state.doc.resolve(to)
    const inCell = Array.from({ length: $to.depth }, (_, index) => $to.node(index + 1))
      .some(node => ['cell', 'header_cell'].includes(node.type.spec.tableRole))
    // A paste adds an attachment. Only the explicit image editor replaces
    // an existing object, and selected prose stays in the document.
    if (inCell || ($to.parent.type === paragraph && !$to.parent.content.size)) {
      update(state.tr.insert(to, image))
    } else {
      const after = $to.depth ? $to.after() : to
      update(state.tr.insert(after, paragraph.create(null, image)))
    }
  }

  function image() {
    const target = selectedNode('image')
    const { from, to } = view().state.selection
    const destination = target ? { from: target.position, to: target.position + 1, replace: true } : { from, to }
    const attrs = target?.node.attrs
    show(target ? '编辑图片' : '插入图片', () => {
      const path = field('相对路径', attrs?.src)
      const alt = field('替代文字', attrs?.alt)
      button('选择本地图片…', () => {
        imageDestination = { ...destination, alt: alt.value, title: attrs?.title ?? '' }
        dialog.close()
        filePicker.click()
      })
      return () => {
        const src = path.value.trim()
        if (!src || /^(?:[a-z][a-z0-9+.-]*:|\/)/i.test(src)) { path.focus(); return false }
        insertImage({ src, alt: alt.value, title: attrs?.title ?? '' }, destination)
      }
    })
  }

  async function importImage(file, destination) {
    if (!file || !canEdit()) return
    if (file.size > 15 * 1024 * 1024) { notice('图片超过 15 MB'); return }
    const id = String(++importSequence)
    imports.set(id, destination)
    try {
      const encoded = await new Promise((resolve, reject) => {
        const reader = new FileReader()
        reader.onload = () => resolve(String(reader.result).split(',', 2)[1])
        reader.onerror = reject
        reader.readAsDataURL(file)
      })
      post({ type: 'importImage', id, mime: file.type, data: encoded })
    } catch {
      imports.delete(id)
      notice('无法读取所选图片')
    }
  }

  filePicker.addEventListener('change', () => {
    const file = filePicker.files[0]
    if (imageDestination) importImage(file, imageDestination)
    imageDestination = null
    filePicker.value = ''
  })

  root.addEventListener('paste', event => {
    if (!canEdit() || !view() || event.defaultPrevented) return
    const { state } = view()
    const file = [...(event.clipboardData?.files ?? [])].find(value => value.type.startsWith('image/'))
    if (file && !state.selection.$head.parent.type.spec.code) {
      event.preventDefault()
      const { from, to } = state.selection
      importImage(file, { from, to })
      return
    }
    const text = event.clipboardData?.getData('text/plain') ?? ''
    if (!isInTable(state) || !text.includes('\t') || /<table[\s>]/i.test(event.clipboardData?.getData('text/html') ?? '')) return
    const { schema } = state
    const rows = spreadsheetRows(text)
    if (!rows.length || rows.length * rows[0].length > 4000) return
    const table = schema.nodes.table.create(null, rows.map(row => schema.nodes.table_row.create(null,
      row.map(value => schema.nodes.table_cell.create(null, schema.nodes.paragraph.create(null,
        value ? schema.text(value) : null))),
    )))
    if (pasteTable(view(), event, new Slice(Fragment.from(table), 0, 0))) event.preventDefault()
  }, true)

  function acceptFileDrag(event) {
    if (!canEdit() || !Array.from(event.dataTransfer?.types ?? []).includes('Files')) return
    event.preventDefault()
    event.dataTransfer.dropEffect = 'copy'
  }
  root.addEventListener('dragenter', acceptFileDrag)
  root.addEventListener('dragover', acceptFileDrag)
  root.addEventListener('drop', event => {
    if (!canEdit() || !event.dataTransfer?.files.length) return
    event.preventDefault()
    event.stopPropagation()
    const file = [...event.dataTransfer.files].find(value => value.type.startsWith('image/'))
    if (!file) { notice('请选择图片文件'); return }
    const editor = view()
    const hit = editor.posAtCoords({ left: event.clientX, top: event.clientY })
    const position = hit?.pos ?? editor.state.selection.from
    importImage(file, { from: position, to: position })
  }, true)

  root.addEventListener('click', event => {
    const element = event.target.closest('a, [data-reference]')
    if (!element) return
    event.preventDefault()
    if (event.metaKey) openTarget(element.dataset.reference ?? element.getAttribute('href'), element.dataset.kind)
  })

  function code() {
    const target = selectedNode('code_block')
    show(target ? '代码块设置' : '插入代码块', () => {
      const language = field('语言', target?.node.attrs.language)
      const info = field('围栏参数', target?.node.attrs.info)
      if (target) button('复制代码', () => {
        post({ type: 'copyCode', text: target.node.textContent })
        notice('代码已复制')
      })
      return () => {
        const state = view().state
        const type = state.schema.nodes.code_block
        const attrs = { language: language.value.trim(), info: info.value.trim() }
        if (/\s/.test(attrs.language) || /[\r\n`]/.test(attrs.language + attrs.info)) {
          language.focus()
          return false
        }
        if (target) update(state.tr.setNodeMarkup(target.position, type, { ...target.node.attrs, ...attrs }))
        else {
          const value = state.doc.textBetween(state.selection.from, state.selection.to, '\n')
          const tr = state.tr.replaceSelectionWith(type.create(attrs, value ? state.schema.text(value) : null))
          update(tr)
        }
      }
    })
  }

  function formula(inline) {
    const target = selectedNode(inline ? 'inline_math' : 'block_math')
    const startingText = target?.node.attrs.tex ?? view().state.doc.textBetween(view().state.selection.from, view().state.selection.to)
    show(target ? '编辑公式' : inline ? '插入行内公式' : '插入独立公式', () => {
      const tex = field('LaTeX', startingText, !inline)
      return () => {
        const state = view().state
        const value = tex.value.trim()
        if (!value || (inline && /\r|\n/.test(value))) { tex.focus(); return false }
        const attrs = { tex: value, info: target?.node.attrs.info ?? '' }
        const type = state.schema.nodes[inline ? 'inline_math' : 'block_math']
        if (target) update(state.tr.setNodeMarkup(target.position, type, attrs))
        else update(state.tr.replaceSelectionWith(type.create(attrs)))
      }
    })
  }

  root.addEventListener('dblclick', event => {
    const math = event.target.closest('[data-math]')
    if (!math || !canEdit()) return
    const editor = view()
    const position = editor.posAtDOM(math, 0)
    const inline = math.dataset.math === 'inline'
    const name = inline ? 'inline_math' : 'block_math'
    if (editor.state.doc.nodeAt(position)?.type.name !== name) return
    editor.dispatch(editor.state.tr.setSelection(NodeSelection.create(editor.state.doc, position)))
    formula(inline)
  })

  function callout() {
    const target = selectedNode('callout')
    show(target ? '编辑提示框' : '插入提示框', () => {
      const wrapper = document.createElement('label')
      wrapper.textContent = '类型'
      const select = document.createElement('select')
      for (const [kind, label] of Object.entries(calloutTypes)) select.add(new Option(label, kind))
      select.value = target?.node.attrs.kind ?? 'note'
      wrapper.append(select)
      form.querySelector('.object-fields').append(wrapper)
      return () => {
        const state = view().state
        const kind = select.value
        const type = state.schema.nodes.callout
        if (target) {
          const attrs = target.node.attrs
          return update(state.tr.setNodeMarkup(target.position, type, {
            ...attrs, kind, open: attrs.open.replace(/\.callout-[\w-]+/, `.callout-${kind}`),
          }))
        }
        const attrs = { kind, open: `::: {.callout-${kind}}`, close: ':::' }
        const range = state.selection.$from.blockRange(state.selection.$to)
        const wrapping = range && findWrapping(range, type, attrs)
        if (wrapping) update(state.tr.wrap(range, wrapping).scrollIntoView())
        else update(state.tr.replaceSelectionWith(type.createAndFill(attrs)))
      }
    })
  }

  const objects = { link, image, 'code-block': code, 'inline-math': () => formula(true), 'block-math': () => formula(false), callout }

  function dismissQuick() {
    quickStart = null
    quickMenu.hidden = true
  }

  function chooseQuick(name) {
    const editor = view()
    const start = quickStart
    dismissQuick()
    if (start == null || !editor || !canEdit()) return
    editor.dispatch(editor.state.tr.delete(start, editor.state.selection.head))
    objects[name]?.()
  }

  function updateQuick() {
    const editor = view()
    if (!editor || quickStart == null || !canEdit()) return
    const { $head, empty } = editor.state.selection
    if (!empty || $head.start() !== quickStart) { dismissQuick(); return }
    const typed = $head.parent.textContent.slice(0, $head.parentOffset)
    if (!/^\/[^\s/]*$/.test(typed)) { dismissQuick(); return }
    const query = typed.slice(1).toLowerCase()
    const actions = quickActions.filter(([, title, keywords]) => title.includes(query) || keywords.includes(query))
    if (!actions.length) { quickMenu.hidden = true; return }
    quickIndex = Math.min(quickIndex, actions.length - 1)
    quickMenu.replaceChildren(...actions.map(([name, title], index) => {
      const item = document.createElement('button')
      item.type = 'button'
      item.textContent = title
      item.dataset.action = name
      if (index === quickIndex) item.setAttribute('aria-current', 'true')
      return item
    }))
    quickMenu.hidden = false
    const coord = editor.coordsAtPos($head.pos)
    quickMenu.style.left = `${Math.max(6, Math.min(coord.left, window.innerWidth - quickMenu.offsetWidth - 6))}px`
    const top = coord.bottom + quickMenu.offsetHeight + 6 > window.innerHeight
      ? coord.top - quickMenu.offsetHeight - 4 : coord.bottom + 4
    quickMenu.style.top = `${Math.max(5, top)}px`
  }

  function startQuick() {
    if (!canEdit() || !view()) return
    const { selection } = view().state
    if (!selection.empty || selection.$head.parent.type.name !== 'paragraph' || selection.$head.parentOffset !== 0 || isInTable(view().state)) return
    quickStart = selection.head
    quickIndex = 0
  }
  root.addEventListener('beforeinput', event => {
    if (!event.isComposing && event.inputType === 'insertText' && event.data === '/') startQuick()
  })
  root.addEventListener('compositionstart', dismissQuick)
  document.addEventListener('focusin', event => {
    if (!root.contains(event.target) && !quickMenu.contains(event.target)) dismissQuick()
  })
  window.addEventListener('scroll', () => { if (!quickMenu.hidden) updateQuick() }, { passive: true })
  quickMenu.addEventListener('pointerdown', event => event.preventDefault())
  quickMenu.addEventListener('click', event => {
    const name = event.target.closest('button')?.dataset.action
    if (name) chooseQuick(name)
  })

  function matches() {
    const result = []
    if (!query.value || !view()) return result
    const pattern = new RegExp(query.value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'giu')
    view().state.doc.descendants((node, position) => {
      if (!node.isTextblock) return true
      const text = node.textBetween(0, node.content.size, '', '\uFFFC')
      for (const match of text.matchAll(pattern)) {
        result.push({ from: position + match.index + 1, to: position + match.index + 1 + match[0].length })
      }
      return false
    })
    return result
  }

  function stepFind(direction, reset = false) {
    const found = matches()
    if (!found.length) { currentMatch = -1; count.textContent = query.value ? '0 项' : ''; return }
    if (reset || currentMatch < 0) {
      const at = view().state.selection.from
      const nearest = found.findIndex(match => match.from >= at)
      currentMatch = nearest < 0 ? 0 : nearest
    } else currentMatch = (currentMatch + direction + found.length) % found.length
    const target = found[currentMatch]
    const state = view().state
    view().dispatch(state.tr.setSelection(TextSelection.create(state.doc, target.from, target.to)).scrollIntoView())
    count.textContent = `${currentMatch + 1} / ${found.length}`
  }

  function showFind(replace = false) {
    const state = view()?.state
    if (!state) return
    const { from, to } = state.selection
    if (find.hidden && from !== to) query.value = state.doc.textBetween(from, to)
    find.hidden = false
    find.classList.toggle('show-replace', replace && canEdit())
    replacement.disabled = !canEdit()
    stepFind(0, true)
    query.focus()
    query.select()
  }

  document.getElementById('find-toggle').addEventListener('click', () => showFind())
  find.addEventListener('click', event => {
    const action = event.target.closest('button')?.dataset.find
    if (action === 'close') { find.hidden = true; view()?.focus() }
    if (action === 'next') stepFind(1)
    if (action === 'previous') stepFind(-1)
    if (action === 'show-replace') find.classList.toggle('show-replace', canEdit() && !find.classList.contains('show-replace'))
    if ((action === 'replace' || action === 'all') && canEdit()) {
      const found = matches()
      const tr = view().state.tr
      const targets = action === 'all' ? found.reverse() : [found[currentMatch]].filter(Boolean)
      for (const match of targets) tr.insertText(replacement.value, match.from, match.to)
      if (tr.docChanged) { view().dispatch(tr); commit(); stepFind(0, true) }
    }
  })
  query.addEventListener('input', () => stepFind(0, true))

  document.addEventListener('keydown', event => {
    if (event.isComposing || !view() || dialog.open) return
    if (event.metaKey && event.code === 'KeyF') {
      event.preventDefault()
      event.stopPropagation()
      showFind(event.altKey)
      return
    }
    if (find.contains(event.target)) {
      if (event.key === 'Escape') { event.preventDefault(); find.hidden = true; view().focus() }
      if (event.key === 'Enter' && event.target === query) { event.preventDefault(); stepFind(event.shiftKey ? -1 : 1) }
      return
    }
    if (!quickMenu.hidden && root.contains(event.target)) {
      const items = [...quickMenu.querySelectorAll('button')]
      if (event.key === 'Escape') { event.preventDefault(); dismissQuick(); return }
      if (event.key === 'Enter' && items.length) {
        event.preventDefault()
        chooseQuick(items[quickIndex].dataset.action)
        return
      }
      if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
        event.preventDefault()
        quickIndex = (quickIndex + items.length + (event.key === 'ArrowDown' ? 1 : -1)) % items.length
        updateQuick()
        return
      }
    }
    if (root.contains(event.target) && event.key === '/' && !event.metaKey && !event.altKey && !event.ctrlKey) startQuick()
    if (canEdit() && root.contains(event.target) && event.key === 'Backspace' &&
        !event.metaKey && !event.altKey && !event.ctrlKey && undoInputRule(view().state, view().dispatch)) {
      event.preventDefault()
      event.stopPropagation()
      commit()
      return
    }
    if (!canEdit() || !root.contains(event.target) || event.key !== 'Tab' || event.metaKey || event.altKey || event.ctrlKey) return
    const editor = view()
    if (editor.state.selection.$head.parent.type.spec.code) {
      event.preventDefault()
      event.stopPropagation()
      if (!event.shiftKey) update(editor.state.tr.insertText('  '))
      else {
        const { $head } = editor.state.selection
        const content = $head.parent.textContent
        const line = content.lastIndexOf('\n', $head.parentOffset - 1) + 1
        const indentation = /^(?: {1,2}|\t)/.exec(content.slice(line))?.[0].length ?? 0
        if (indentation) update(editor.state.tr.delete($head.start() + line, $head.start() + line + indentation))
      }
    } else if (isInTable(editor.state)) {
      const step = goToNextCell(event.shiftKey ? -1 : 1)
      if (step(editor.state, editor.dispatch)) {
        event.preventDefault()
        event.stopPropagation()
      } else if (!event.shiftKey && addRowAfter(editor.state, editor.dispatch)) {
        event.preventDefault()
        event.stopPropagation()
        goToNextCell(1)(editor.state, editor.dispatch)
        commit()
      }
    }
  }, true)

  return {
    quickChanged: updateQuick,
    beginImageDrop({ id, x, y }) {
      if (!canEdit() || !view()) return false
      const editor = view()
      const hit = editor.posAtCoords({ left: x, top: y })
      const position = hit?.pos ?? editor.state.selection.to
      imports.set(id, { from: position, to: position })
      return true
    },
    command(name) {
      const action = objects[name]
      if (!action) return false
      action()
      return true
    },
    editImageAt(position) {
      const editor = view()
      editor.dispatch(editor.state.tr.setSelection(NodeSelection.create(editor.state.doc, position)))
      image()
    },
    map(mapping) {
      for (const pending of imports.values()) {
        pending.from = mapping.map(pending.from, 1)
        pending.to = Math.max(pending.from, mapping.map(pending.to, -1))
      }
    },
    receiveImage({ id, path, error }) {
      const destination = imports.get(id)
      imports.delete(id)
      if (!destination || !canEdit()) return
      if (!path) { notice(error || '图片保存失败'); return }
      insertImage({ src: path, alt: destination.alt || '图片', title: destination.title || '' }, destination)
    },
  }
}

export function spreadsheetRows(text) {
  const rows = [[]]
  let value = ''
  let quoted = false
  for (let index = 0; index < text.length; index++) {
    const char = text[index]
    if (char === '"' && quoted && text[index + 1] === '"') { value += '"'; index++; continue }
    if (char === '"' && (quoted || !value)) { quoted = !quoted; continue }
    if (!quoted && (char === '\t' || char === '\n' || char === '\r')) {
      rows.at(-1).push(value)
      value = ''
      if (char !== '\t') {
        if (char === '\r' && text[index + 1] === '\n') index++
        rows.push([])
      }
    } else value += /[\r\n]/.test(char) ? (char === '\r' && text[index + 1] === '\n' ? '' : ' ') : char
  }
  if (value || rows.at(-1).length || !rows.length) rows.at(-1).push(value)
  if (rows.at(-1).length === 0) rows.pop()
  const width = rows.reduce((max, row) => Math.max(max, row.length), 0)
  return rows.map(row => Array.from({ length: width }, (_, column) => row[column] ?? ''))
}
