import { Editor, defaultValueCtx, editorViewCtx, editorViewOptionsCtx, preserveSourceCtx, remarkCtx, rootCtx } from '@milkdown/kit/core'
import {
  toggleStrongCommand, toggleEmphasisCommand, toggleInlineCodeCommand,
  turnIntoTextCommand, wrapInHeadingCommand, wrapInBulletListCommand, wrapInOrderedListCommand,
  wrapInBlockquoteCommand, codeBlockAttr,
} from '@milkdown/kit/preset/commonmark'
import {
  gfm, insertTableCommand, addRowAfterCommand, addColAfterCommand, setAlignCommand,
  toggleTaskListCommand,
} from '@milkdown/kit/preset/gfm'
import { deleteColumn, deleteRow, isInTable } from '@milkdown/kit/prose/tables'
import { $prose, callCommand, getMarkdown, parseMarkdown, setMarkdown } from '@milkdown/kit/utils'
import { Plugin, Selection } from '@milkdown/kit/prose/state'
import { harnessCommonmark } from './markdown-syntax.mjs'
import { positionMap } from './position-map.mjs'
import { installEditorTools } from './editor-tools.mjs'
import { technicalMarkdown } from './technical-markdown.mjs'

const documentRoot = document.getElementById('document')
const metadata = document.getElementById('metadata')
const toolbar = document.getElementById('toolbar')
const outline = document.getElementById('outline')

let editor
let loadedText = ''
let frontmatter = ''
let applying = false
let editable = true
let composing = false
let queuedUpdate
let hostRevision = 0
let updateScheduled = false
let publishTimer = 0
let typing = false
let outlineEntries = []

const tools = installEditorTools({
  view: () => editor?.ctx.get(editorViewCtx), post,
  canEdit: () => editable && !composing,
  commit: () => { typing = false; publish() },
})

function post(value) {
  window.webkit?.messageHandlers.harnessEditor?.postMessage(value)
}

const commands = {
  bold: toggleStrongCommand,
  italic: toggleEmphasisCommand,
  code: toggleInlineCodeCommand,
  paragraph: turnIntoTextCommand,
  h1: [wrapInHeadingCommand, 1],
  h2: [wrapInHeadingCommand, 2],
  h3: [wrapInHeadingCommand, 3],
  bullet: wrapInBulletListCommand,
  ordered: wrapInOrderedListCommand,
  quote: wrapInBlockquoteCommand,
  task: toggleTaskListCommand,
  table: [insertTableCommand, { row: 3, col: 3 }],
  row: addRowAfterCommand,
  column: addColAfterCommand,
  left: [setAlignCommand, 'left'],
  center: [setAlignCommand, 'center'],
  right: [setAlignCommand, 'right'],
}

function splitFrontmatter(text) {
  const match = /^(?:\uFEFF)?---[ \t]*\r?\n[\s\S]*?\r?\n(?:---|\.\.\.)[ \t]*(?:\r?\n|$)(?:[ \t]*\r?\n)*/.exec(text)
  return match ? [match[0], text.slice(match[0].length)] : ['', text]
}

function contents() {
  return frontmatter + editor.action(getMarkdown())
}

function publish() {
  if (!editor || applying || composing || !editable) return
  const markdown = contents()
  if (markdown === loadedText) return
  const previous = loadedText
  loadedText = markdown
  post({ type: 'edit', previous, markdown, typing })
  typing = false
}

function schedulePublish() {
  // 轻量防抖：跟手写感优先，但仍合并同一次输入突发，减少宿主回写次数
  window.clearTimeout(publishTimer)
  publishTimer = window.setTimeout(() => {
    publish()
  }, 48)
}

function selectionState() {
  if (!editor) return
  const view = editor.ctx.get(editorViewCtx)
  const { selection } = view.state
  const inTable = isInTable(view.state)
  toolbar.querySelectorAll('[data-in-table]').forEach((element) => {
    element.disabled = !editable || !inTable
  })
  const marks = selection.empty ? view.state.storedMarks ?? selection.$from.marks() : null
  const markTypes = { bold: 'strong', italic: 'emphasis', code: 'inlineCode' }
  for (const [command, name] of Object.entries(markTypes)) {
    const mark = view.state.schema.marks[name]
    const active = mark && (marks ? mark.isInSet(marks) : view.state.doc.rangeHasMark(selection.from, selection.to, mark))
    const button = toolbar.querySelector(`[data-command="${command}"]`)
    if (button) button.setAttribute('aria-pressed', String(Boolean(active)))
  }
}

function scheduleChange() {
  if (updateScheduled) return
  updateScheduled = true
  queueMicrotask(() => {
    updateScheduled = false
    schedulePublish()
    selectionState()
    refreshOutline()
  })
}

const hostUpdates = $prose(() => new Plugin({
  state: {
    init: () => null,
    apply(transaction) {
      if (transaction.docChanged) tools.map(transaction.mapping)
      return null
    },
  },
  view() {
    return {
      update(view, previous) {
        if (!view.state.doc.eq(previous.doc) || !view.state.selection.eq(previous.selection)) queueMicrotask(tools.quickChanged)
        if (!view.state.doc.eq(previous.doc)) scheduleChange()
        else if (!view.state.selection.eq(previous.selection)) selectionState()
      },
    }
  },
}))

function setDocument(markdown, revision) {
  if (!editor || revision < hostRevision) return
  hostRevision = revision
  if (composing) {
    queuedUpdate = { markdown, revision }
    return
  }
  if (markdown === loadedText) {
    post({ type: 'documentAcknowledged', revision, applied: true })
    return
  }
  const previous = loadedText
  publish()
  if (loadedText !== previous) {
    post({ type: 'documentAcknowledged', revision, applied: false })
    return
  }
  applying = true
  const [header, body] = splitFrontmatter(markdown)
  try {
    editor.action(setMarkdown(body, { origin: 'host' }))
    frontmatter = header
    loadedText = markdown
    showMetadata()
    post({ type: 'documentAcknowledged', revision, applied: true })
  } catch (error) {
    post({ type: 'error', message: String(error.message ?? error) })
  } finally {
    applying = false
  }
}

function showMetadata() {
  metadata.hidden = frontmatter === ''
  metadata.querySelector('pre').textContent = frontmatter.trimEnd()
}

function localImageView(node, _view, getPos) {
  const dom = document.createElement('span')
  dom.className = 'local-image'
  const image = document.createElement('img')
  const missing = document.createElement('span')
  missing.className = 'missing-image'
  dom.append(image, missing)
  function setMissing(value) {
    image.hidden = value
    missing.hidden = !value
  }
  image.addEventListener('load', () => setMissing(false))
  image.addEventListener('error', () => setMissing(true))
  dom.addEventListener('dblclick', () => {
    const position = getPos()
    if (!editable || position == null) return
    tools.editImageAt(position)
  })
  function render(value) {
    const { src, alt, title } = value.attrs
    image.alt = alt || ''
    image.title = title || ''
    missing.textContent = alt ? `图片不可用 · ${alt}` : '图片不可用'
    missing.title = src
    setMissing(false)
    if (/^data:image\/(?:png|jpeg|gif|webp);/i.test(src || '')) {
      image.src = src
    } else if (src && !/^(?:[a-z][a-z0-9+.-]*:|\/)/i.test(src)) {
      image.src = `harness-asset://local/${encodeURIComponent(src)}`
    } else {
      image.removeAttribute('src')
      setMissing(true)
    }
  }
  render(node)
  return {
    dom,
    update(next) {
      if (next.type !== node.type) return false
      render(next)
      return true
    },
    ignoreMutation: () => true,
  }
}

function runCommand(name) {
  if (!editor || !editable) return
  if (tools.command(name)) return
  if (name === 'undo' || name === 'redo') {
    publish()
    post({ type: name })
    focusEditor()
    return
  }
  const view = editor.ctx.get(editorViewCtx)
  typing = false
  const direct = { 'remove-row': deleteRow, 'remove-column': deleteColumn }[name]
  const entry = commands[name]
  if (direct) direct(view.state, view.dispatch, view)
  else if (entry) {
    const [command, value] = Array.isArray(entry) ? entry : [entry]
    editor.action(callCommand(command.key, value))
  } else return
  view.focus()
  publish()
}

function focusEditor() {
  if (!editor) return
  const view = editor.ctx.get(editorViewCtx)
  view.focus()
}

toolbar.addEventListener('pointerdown', (event) => {
  if (event.target.closest('button[data-command]')) event.preventDefault()
})
toolbar.addEventListener('click', (event) => {
  const button = event.target.closest('button[data-command]')
  if (button) {
    button.closest('details')?.removeAttribute('open')
    runCommand(button.dataset.command)
  }
})
toolbar.addEventListener('change', (event) => {
  const select = event.target.closest('select')
  if (select && select.value) {
    runCommand(select.value)
    select.value = ''
  }
})

documentRoot.addEventListener('compositionstart', () => { composing = true })
documentRoot.addEventListener('beforeinput', event => {
  typing = ['insertText', 'deleteContentBackward', 'deleteContentForward'].includes(event.inputType)
})
documentRoot.addEventListener('compositionend', () => {
  composing = false
  setTimeout(() => {
    if (queuedUpdate !== undefined) {
      const update = queuedUpdate
      queuedUpdate = undefined
      if (update.revision === hostRevision) setDocument(update.markdown, update.revision)
      else publish()
    } else {
      publish()
    }
  }, 0)
})
documentRoot.addEventListener('focusin', () => post({ type: 'focus' }))
documentRoot.addEventListener('focusout', (event) => {
  // 焦点仍在编辑器/工具栏内时不算失焦
  if (event.relatedTarget && document.body.contains(event.relatedTarget)
      && (documentRoot.contains(event.relatedTarget) || toolbar.contains(event.relatedTarget))) {
    return
  }
  publish()
  post({ type: 'blur' })
})

// RStudio Visual 常见快捷键
document.addEventListener('keydown', (event) => {
  if (!editable || !editor || event.isComposing || composing || !documentRoot.contains(event.target)) return
  const meta = event.metaKey || event.ctrlKey
  if (!meta) return
  const key = event.key.toLowerCase()
  const map = {
    b: 'bold',
    i: 'italic',
    e: 'code',
    z: event.shiftKey ? 'redo' : 'undo',
  }
  const command = map[key]
  if (!command) return
  // 让浏览器原生/系统快捷键让路给编辑器
  if (key === 'z' && (event.target === document.body || documentRoot.contains(event.target))) {
    event.preventDefault()
    runCommand(command)
  } else if (key !== 'z') {
    event.preventDefault()
    runCommand(command)
  }
})

function refreshOutline() {
  if (outline.hidden || !editor) return
  const entries = Array.from(documentRoot.querySelectorAll('h1,h2,h3,h4,h5,h6'), heading => ({
    heading, title: heading.textContent.trim(),
  }))
  if (entries.length === outlineEntries.length && outline.childElementCount && entries.every(({ heading, title }, index) =>
    heading === outlineEntries[index].heading && title === outlineEntries[index].title)) return
  outlineEntries = entries

  if (!entries.length) {
    const empty = document.createElement('span')
    empty.textContent = '暂无标题'
    outline.replaceChildren(empty)
    return
  }

  outline.replaceChildren(...entries.map(({ heading, title }) => {
    const item = document.createElement('button')
    item.type = 'button'
    item.textContent = title || '空标题'
    item.style.paddingInlineStart = `${7 + (Number(heading.tagName[1]) - 1) * 11}px`
    item.addEventListener('click', () => {
      if (!heading.isConnected) return
      const top = heading.getBoundingClientRect().top - toolbar.getBoundingClientRect().bottom - 14
      window.scrollBy(0, top)
      outline.querySelector('[aria-current]')?.removeAttribute('aria-current')
      item.setAttribute('aria-current', 'location')
    })
    return item
  }))
}

function mapPositions(view) {
  const markdown = editor.action(getMarkdown())
  const blocks = editor.action(parseMarkdown(markdown)).blocks ?? []
  return positionMap(view.state.doc, markdown, blocks, editor.ctx.get(remarkCtx).parse(markdown))
}

window.harnessVisual = {
  async start(markdown, revision) {
    hostRevision = revision
    const [header, body] = splitFrontmatter(markdown)
    frontmatter = header
    loadedText = markdown
    showMetadata()
    try {
      editor = await Editor.make()
        .config((ctx) => {
          ctx.set(rootCtx, documentRoot)
          ctx.set(defaultValueCtx, body)
          ctx.set(preserveSourceCtx, true)
          ctx.set(codeBlockAttr.key, node => ({ pre: { 'data-language': node.attrs.language }, code: {} }))
          ctx.update(editorViewOptionsCtx, (options) => ({
            ...options,
            editable: () => editable,
            attributes: { 'aria-label': '可视化正文', spellcheck: 'false' },
            nodeViews: { ...options.nodeViews, image: localImageView },
          }))
        })
        .use(technicalMarkdown)
        .use(harnessCommonmark)
        .use(gfm)
        .use(hostUpdates)
        .create()
      selectionState()
      refreshOutline()
      post({ type: 'loaded', revision })
      return true
    } catch (error) {
      post({ type: 'error', message: String(error.message ?? error) })
      return false
    }
  },
  setDocument,
  receiveImage: tools.receiveImage,
  beginImageDrop: tools.beginImageDrop,
  focus: focusEditor,
  sourcePosition() {
    if (!editor) return 0
    publish()
    const view = editor.ctx.get(editorViewCtx)
    return frontmatter.length + mapPositions(view).toSource(view.state.selection.head)
  },
  revealSourcePosition(position) {
    if (!editor) return
    const view = editor.ctx.get(editorViewCtx)
    const target = mapPositions(view).toVisual(Math.max(0, position - frontmatter.length))
    const caret = Selection.near(view.state.doc.resolve(target))
    view.dispatch(view.state.tr.setSelection(caret))
    const bounds = view.coordsAtPos(caret.head)
    const toolbarBottom = toolbar.getBoundingClientRect().bottom + 12
    if (bounds.top < toolbarBottom || bounds.bottom > window.innerHeight - 20) {
      window.scrollBy(0, bounds.top - window.innerHeight / 2)
    }
  },
  configure(values) {
    editable = values.editable
    outline.hidden = !values.showOutline
    refreshOutline()
    document.documentElement.style.setProperty('--horizontal', `${values.horizontal}px`)
    document.documentElement.style.setProperty('--vertical', `${values.vertical}px`)
    document.documentElement.style.setProperty('--measure', `${values.width}px`)
    toolbar.querySelectorAll('button[data-command], button[data-command-state], select').forEach((element) => {
      element.disabled = !editable
    })
    if (editor) {
      const view = editor.ctx.get(editorViewCtx)
      view.setProps({ editable: () => editable })
      selectionState()
    }
  },
}
post({ type: 'ready' })
