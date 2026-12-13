import { codeBlockSchema, commonmark, remarkInlineLinkPlugin } from '@milkdown/kit/preset/commonmark'
import { $nodeSchema, $remark } from '@milkdown/kit/utils'

const codeSchema = codeBlockSchema.extendSchema(original => ctx => {
  const spec = original(ctx)
  return {
    ...spec,
    attrs: { ...spec.attrs, info: { default: '' }, fence: { default: '' } },
    parseMarkdown: {
      ...spec.parseMarkdown,
      runner(state, node, type) {
        state.openNode(type, { language: node.lang ?? '', info: node.meta ?? '', fence: node.harnessFence ?? '' })
        if (node.value) state.addText(node.value)
        state.closeNode()
      },
    },
    toMarkdown: {
      ...spec.toMarkdown,
      runner(state, node) {
        state.addNode(node.attrs.fence ? 'harnessCode' : 'code', undefined, node.textContent, {
          lang: node.attrs.language, meta: node.attrs.info || undefined, fence: node.attrs.fence,
        })
      },
    },
  }
})

const inlineSource = $nodeSchema('source_inline', () => ({
  group: 'inline', inline: true, atom: true,
  attrs: { raw: {}, label: {}, kind: {}, target: { default: '' } },
  toDOM(node) {
    const { kind, raw, label, target } = node.attrs
    return ['span', { class: `source-inline ${kind}`, title: raw, 'data-reference': target, 'data-kind': kind }, label]
  },
  parseMarkdown: {
    match: node => node.type === 'harnessInline',
    runner: (state, node, type) => state.addNode(type, node.attrs),
  },
  toMarkdown: {
    match: node => node.type.name === 'source_inline',
    runner: (state, node) => state.addNode('harnessInline', undefined, node.attrs.raw),
  },
}))

const definition = $nodeSchema('source_definition', () => ({
  group: 'block', atom: true,
  attrs: { raw: {} },
  toDOM: node => ['pre', { class: 'source-definition', title: 'Markdown 的链接定义' }, node.attrs.raw],
  parseMarkdown: {
    match: node => node.type === 'harnessDefinition',
    runner: (state, node, type) => state.addNode(type, { raw: node.value }),
  },
  toMarkdown: {
    match: node => node.type.name === 'source_definition',
    runner: (state, node) => state.addNode('harnessDefinition', undefined, node.attrs.raw),
  },
}))

const printRaw = node => node.value
function writeFence(node) {
  const char = node.fence[0]
  const existing = node.value.match(new RegExp(`^ {0,3}${char}{3,}(?=[\\t ]*$)`, 'gm')) ?? []
  const fence = char.repeat(Math.max(node.fence.length, ...existing.map(marker => marker.trimStart().length + 1)))
  const header = [node.lang, node.meta].filter(Boolean).join(' ')
  return `${fence}${header}\n${node.value ? `${node.value}\n` : ''}${fence}`
}

// Run before the preset splits soft line breaks into separate nodes. Only
// recognize literal wikilinks, never escaped brackets or code spans.
const preserveSyntax = $remark('harnessPreserveSyntax', () => function () {
  const data = this.data()
  const extensions = data.toMarkdownExtensions ??= []
  extensions.push({
    handlers: { harnessInline: printRaw, harnessDefinition: printRaw, harnessCode: writeFence },
  })
  return (tree, file) => {
    const source = String(file.value)
    const definitions = new Map()
    function collect(node) {
      if (node.type === 'definition' && !definitions.has(node.identifier)) definitions.set(node.identifier, node.url)
      node.children?.forEach(collect)
    }
    collect(tree)
    function transform(node) {
      const range = node.position
      if (range && node.type === 'code') {
        node.harnessFence = /^ {0,3}(`{3,}|~{3,})/.exec(source.slice(range.start.offset, range.end.offset))?.[1] ?? ''
      }
      if (node.type === 'text' && range) {
        const base = range.start.offset
        const raw = source.slice(base, range.end.offset)
        if (raw === node.value && raw.includes('[[')) {
          const parts = []
          let end = 0
          for (const match of raw.matchAll(/\[\[([^\[\]|\r\n]+)(?:\|([^\[\]\r\n]+))?\]\]/g)) {
            const [text, target, alias] = match
            const at = match.index
            if (at > end) parts.push({ type: 'text', value: raw.slice(end, at) })
            parts.push({ type: 'harnessInline', attrs: { raw: text, label: alias ?? target, target, kind: 'wiki' } })
            end = at + text.length
          }
          if (end) {
            if (end < raw.length) parts.push({ type: 'text', value: raw.slice(end) })
            return parts
          }
        }
      }
      if (range && node.type === 'definition') {
        return [{ ...node, type: 'harnessDefinition', value: source.slice(range.start.offset, range.end.offset) }]
      }
      if (range && (node.type === 'linkReference' || node.type === 'imageReference')) {
        const raw = source.slice(range.start.offset, range.end.offset)
        return [{
          ...node, type: 'harnessInline', children: undefined,
          attrs: { raw, label: node.alt || node.children?.map(child => child.value ?? '').join('') || node.label,
            target: definitions.get(node.identifier) ?? '', kind: 'reference' },
        }]
      }
      if (node.children) node.children = node.children.flatMap(transform)
      return [node]
    }
    transform(tree)
  }
})

export const harnessCommonmark = [preserveSyntax, commonmark.filter(plugin =>
  !codeBlockSchema.includes(plugin) && !remarkInlineLinkPlugin.includes(plugin)), codeSchema, inlineSource, definition].flat()
