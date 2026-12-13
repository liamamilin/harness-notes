// Markdown source offsets and ProseMirror positions both use UTF-16. Keep
// each text block inside its parser range, so identical table cells and
// headings are mapped by occurrence rather than by a document-wide search.
export function positionMap(doc, markdown, blocks, syntaxTree) {
  const ranges = []
  function collect(node) {
    if (['paragraph', 'heading', 'tableCell', 'code'].includes(node.type) && node.position) {
      let { offset: from } = node.position.start
      const { offset: to } = node.position.end
      if (node.type === 'code' && /^\s*(?:`{3,}|~{3,})/.test(markdown.slice(from, to))) {
        const lineEnd = markdown.indexOf('\n', from)
        if (lineEnd >= 0 && lineEnd < to) from = lineEnd + 1
      }
      ranges.push({ from, to })
      return
    }
    node.children?.forEach(collect)
  }
  collect(syntaxTree)

  const points = []
  let rangeIndex = 0
  doc.forEach((node, offset, index) => {
    const block = blocks[index]
    if (!block) return
    while (rangeIndex < ranges.length && ranges[rangeIndex].to <= block.from) rangeIndex++
    const mapBlock = (textBlock, start) => {
      const range = ranges[rangeIndex]
      if (range && range.from >= block.from && range.to <= block.to) {
        rangeIndex++
        mapText(textBlock, start, range, markdown, points)
      } else {
        points.push({ visual: start, source: block.from })
      }
    }
    if (node.isTextblock) mapBlock(node, offset + 1)
    else node.descendants((child, position) => {
      if (!child.isTextblock) return true
      mapBlock(child, offset + position + 2)
      return false
    })
  })

  function nearest(value, from, to) {
    let best = points[0]
    for (const point of points) {
      if (point[from] === value) return point[to]
      if (Math.abs(point[from] - value) < Math.abs(best[from] - value)) best = point
    }
    return best?.[to] ?? (to === 'visual' ? 1 : 0)
  }
  return {
    toSource: position => nearest(position, 'visual', 'source'),
    toVisual: position => nearest(position, 'source', 'visual'),
  }
}

function mapText(node, start, { from, to }, markdown, points) {
  const raw = markdown.slice(from, to)
  let cursor = 0
  const add = (visual, source) => points.push({ visual, source: from + source })
  if (!node.childCount) add(start, 0)
  node.forEach((inline, offset) => {
    const position = start + offset
    if (!inline.isText) {
      const token = inline.attrs.raw
      const match = token ? raw.indexOf(token, cursor) : -1
      if (match >= 0) {
        add(position, match)
        cursor = match + token.length
      } else if (inline.type.name === 'hardbreak') {
        const line = raw.indexOf('\n', cursor)
        if (line >= 0) cursor = line + 1
      } else if (inline.type.name === 'image') {
        const image = /!\[[^\n]*?\]\([^\n]*?\)/.exec(raw.slice(cursor))
        if (image) cursor += image.index + image[0].length
      }
      add(position + inline.nodeSize, cursor)
      return
    }
    // Consume link destinations after the last text segment in the link;
    // text to the right can otherwise match its own URL or title.
    const text = inline.text
    const exact = raw.indexOf(text, cursor)
    if (exact >= 0) {
      for (let index = 0; index < text.length; index++) add(position + index, exact + index)
      cursor = exact + text.length
    } else {
      for (let index = 0; index < text.length; index++) {
        const match = raw.indexOf(text[index], cursor)
        // Keep unmatched characters near their source instead of jumping
        // to a different token (for example a decoded HTML entity).
        if (match >= cursor && match - cursor <= 12) cursor = match
        add(position + index, cursor)
        if (raw[cursor] === text[index]) cursor++
      }
    }
    add(position + text.length, cursor)
    const link = inline.marks.find(mark => mark.type.name === 'link')
    const next = node.childAfter(offset + inline.nodeSize).node
    if (link && !link.isInSet(next?.marks ?? []) && raw.slice(cursor).startsWith('](')) {
      const end = raw.indexOf(')', cursor + 2)
      if (end >= 0) cursor = end + 1
    }
  })
}
