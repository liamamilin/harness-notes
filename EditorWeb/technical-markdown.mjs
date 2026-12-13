import katex from 'katex'
import { mathFromMarkdown, mathToMarkdown } from 'mdast-util-math'
import { math } from 'micromark-extension-math'
import { $nodeSchema, $remark } from '@milkdown/kit/utils'

const mathParser = $remark('harnessMath', () => function () {
  const data = this.data()
  const syntax = data.micromarkExtensions ??= []
  const read = data.fromMarkdownExtensions ??= []
  const write = data.toMarkdownExtensions ??= []
  syntax.push(math())
  read.push(mathFromMarkdown())
  write.push(mathToMarkdown())
})
const moneyLiterals = $remark('harnessMoney', () => function () {
  const parse = this.parser
  this.parser = function (source, file) {
    let code = 0xE000
    while (code <= 0xF8FF && source.includes(String.fromCharCode(code))) code++
    if (code > 0xF8FF) return parse.call(this, source, file)
    const marker = String.fromCharCode(code)
    // A price with a prose separator (such as "$5. See $x$") cannot
    // become the opening delimiter of the next formula. Offsets stay put.
    const masked = source.replace(/(?<![\\$])\$(?=\d+(?:\.\d{1,2})?(?:[，。；！？,;!?)]|\.(?=\s|$)|\s+(?=[\p{L}$]|$)|$))/gu, marker)
    const tree = parse.call(this, masked, file)
    if (masked !== source) {
      function restore(node) {
        for (const key of ['value', 'url', 'title', 'alt', 'label', 'identifier', 'meta']) {
          if (typeof node[key] === 'string') node[key] = node[key].replaceAll(marker, '$')
        }
        node.children?.forEach(restore)
      }
      restore(tree)
    }
    return tree
  }
})

function mathNode(name, astType, inline) {
  return $nodeSchema(name, () => ({
    inline, group: inline ? 'inline' : 'block', atom: true,
    attrs: { tex: { default: '' }, info: { default: '' } },
    toDOM(node) {
      const element = document.createElement(inline ? 'span' : 'div')
      element.className = inline ? 'visual-math inline-math' : 'visual-math block-math'
      element.dataset.math = inline ? 'inline' : 'block'
      element.setAttribute('aria-label', `公式 ${node.attrs.tex}`)
      try {
        element.innerHTML = katex.renderToString(node.attrs.tex, {
          output: 'mathml', displayMode: !inline, trust: false, maxExpand: 200, maxSize: 12,
        })
      } catch {
        element.classList.add('invalid-math')
        element.textContent = node.attrs.tex || '空公式'
        element.title = '双击编辑公式'
      }
      return element
    },
    parseMarkdown: {
      match: node => node.type === astType,
      runner: (state, node, type) => state.addNode(type, { tex: node.value, info: node.meta ?? '' }),
    },
    toMarkdown: {
      match: node => node.type.name === name,
      runner: (state, node) => state.addNode(astType, undefined, node.attrs.tex, { meta: node.attrs.info || null }),
    },
  }))
}

export const calloutTypes = {
  note: '说明', tip: '提示', important: '重要', caution: '注意', warning: '警告',
}

const callout = $nodeSchema('callout', () => ({
  group: 'block', content: 'block+', defining: true,
  attrs: { open: {}, close: { default: ':::' }, kind: { default: 'note' } },
  toDOM: node => ['aside', { class: 'callout', 'data-kind': node.attrs.kind,
    'data-caption': calloutTypes[node.attrs.kind] }, ['div', { class: 'callout-content' }, 0]],
  parseMarkdown: {
    match: node => node.type === 'harnessCallout',
    runner(state, node, type) {
      state.openNode(type, node.attrs)
      if (node.children.length) state.next(node.children)
      else state.addNode(type.schema.nodes.paragraph)
      state.closeNode()
    },
  },
  toMarkdown: {
    match: node => node.type.name === 'callout',
    runner(state, node) {
      state.openNode('harnessCallout', undefined, { attrs: node.attrs })
      state.next(node.content)
      state.closeNode()
    },
  },
}))

function calloutRanges(source, tree) {
  const ignored = []
  function ignoreCode(node) {
    if ((node.type === 'code' || node.type === 'html') && node.position) ignored.push(node.position)
    else node.children?.forEach(ignoreCode)
  }
  ignoreCode(tree)
  const result = []
  const stack = []
  let ignoreIndex = 0
  for (const line of source.matchAll(/[^\n]*(?:\n|$)/g)) {
    const at = line.index
    while (ignored[ignoreIndex]?.end.offset <= at) ignoreIndex++
    if (ignored[ignoreIndex]?.start.offset <= at) continue
    const raw = line[0].replace(/\r?\n$/, '')
    const fence = /^( {0,3})(:{3,})(.*)$/.exec(raw)
    if (!fence) continue
    const [, , marker, tail] = fence
    const kind = /^\s*\{[^}\n]*\.callout-(note|tip|important|caution|warning)(?=[\s}])/.exec(tail)?.[1]
    if (tail.trim()) {
      // Named Pandoc divs can surround a callout or be inside one.
      if (/^\s*\{|^\s+[\w-]+\s*$/.test(tail)) {
        stack.push({ from: at, body: at + line[0].length, marker, kind, open: raw, children: [] })
      }
    } else if (stack.length && marker.length >= stack.at(-1).marker.length) {
      const range = stack.pop()
      const destination = stack.at(-1)?.children ?? result
      if (range.kind) destination.push({ ...range, end: at, to: at + line[0].length, close: raw })
      else destination.push(...range.children)
    }
  }
  return result
}

// Pandoc divs can touch an ordinary paragraph without a blank line. Keep
// the original AST wherever possible, and reparse only nodes cut by a fence.
const calloutParser = $remark('harnessCallouts', () => function () {
  const processor = this
  const data = processor.data()
  const extensions = data.toMarkdownExtensions ??= []
  extensions.push({ handlers: {
    harnessCallout(node, _parent, state, info) {
      const body = state.containerFlow(node, info)
      return `${node.attrs.open}\n${body}\n${node.attrs.close}`
    },
  } })
  return (tree, file) => {
    const source = String(file.value)
    if (!source.includes('.callout-')) return
    const ranges = calloutRanges(source, tree)
    if (!ranges.length) return
    function parsedSlice(from, to) {
      const included = tree.children.filter(node => node.position.end.offset > from && node.position.start.offset < to)
      if (included.every(node => node.position.start.offset >= from && node.position.end.offset <= to)) return included
      const slice = processor.parse(source.slice(from, to))
      const lineOffset = source.slice(0, from).split('\n').length - 1
      function adjust(node) {
        if (node.position) for (const point of [node.position.start, node.position.end]) {
          point.offset += from
          point.line += lineOffset
        }
        node.children?.forEach(adjust)
      }
      slice.children.forEach(adjust)
      return slice.children
    }
    function group(from, to, callouts) {
      const nodes = []
      let at = from
      for (const range of callouts) {
        nodes.push(...parsedSlice(at, range.from), {
          type: 'harnessCallout',
          attrs: { open: range.open, close: range.close, kind: range.kind },
          children: group(range.body, range.end, range.children),
          position: { start: { offset: range.from }, end: { offset: range.to - (source[range.to - 1] === '\n' ? 1 : 0) } },
        })
        at = range.to
      }
      nodes.push(...parsedSlice(at, to))
      return nodes
    }
    tree.children = group(0, source.length, ranges)
  }
})

export const technicalMarkdown = [mathParser, moneyLiterals, calloutParser,
  mathNode('inline_math', 'inlineMath', true), mathNode('block_math', 'math', false), callout].flat()
