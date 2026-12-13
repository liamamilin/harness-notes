import { Editor, defaultValueCtx, editorStateCtx, preserveSourceCtx, remarkCtx } from '@milkdown/kit/core'
import { gfm } from '@milkdown/kit/preset/gfm'
import { getMarkdown, parseMarkdown } from '@milkdown/kit/utils'
import assert from 'node:assert/strict'
import { harnessCommonmark } from './markdown-syntax.mjs'
import { positionMap } from './position-map.mjs'
import { technicalMarkdown } from './technical-markdown.mjs'
import { spreadsheetRows } from './editor-tools.mjs'
const markdown = '# 章节\n\nAlpha text\n同段第二行\n\n- [ ] 待办\n\n| 参数 | 值 |\n| :---- | ---: |\n|   A   | 10 |\n\n```mermaid\nflowchart LR\nA --> B\n```\n'
const editor = await Editor.make().enableView(false).config(ctx => {
  ctx.set(defaultValueCtx, markdown)
  ctx.set(preserveSourceCtx, true)
}).use(harnessCommonmark).use(gfm).create()
assert.equal(editor.action(getMarkdown()), markdown)
const content = editor.ctx.get(editorStateCtx).doc
assert.equal(content.child(1).textContent, 'Alpha text\n同段第二行')
assert.equal(content.child(3).type.name, 'table')
assert.equal(content.lastChild.attrs.language, 'mermaid')
console.log('Markdown round-trip, soft-break paragraph, GFM table and Mermaid source verified')
await editor.destroy()

const fixture = '# 长文章节\n\n改我 [[项目|同名]] 与 [参考][ref]，保留其余。\n\n'
  + '| A | B |\n| --- | --- |\n| 重复 | 重复 |\n\n'
  + '~~~~python run-mode=test\nfirst()\nsecond()\n~~~~\n\n[ref]: https://example.com "标题"\n'
const richEditor = await Editor.make().enableView(false).config(ctx => {
  ctx.set(defaultValueCtx, fixture)
  ctx.set(preserveSourceCtx, true)
}).use(harnessCommonmark).use(gfm).create()
const state = richEditor.ctx.get(editorStateCtx)
assert.equal(richEditor.action(getMarkdown()), fixture)
const { blocks } = richEditor.action(parseMarkdown(fixture))
const map = positionMap(state.doc, fixture, blocks, richEditor.ctx.get(remarkCtx).parse(fixture))
for (const offset of [fixture.indexOf('长文章') + 2, fixture.lastIndexOf('重复') + 1, fixture.indexOf('second') + 3]) {
  assert.equal(map.toSource(map.toVisual(offset)), offset)
}
const before = map.toVisual(fixture.indexOf('改我'))
const code = map.toVisual(fixture.indexOf('second'))
const edit = state.tr.insertText('已改', before, before + 2).insertText('last', code, code + 'second'.length)
richEditor.ctx.set(editorStateCtx, state.apply(edit))
const changed = richEditor.action(getMarkdown())
assert.ok(changed.includes('已改 [[项目|同名]] 与 [参考][ref]，保留其余。'), changed)
assert.ok(changed.includes('[ref]: https://example.com "标题"'), changed)
assert.ok(changed.includes('python run-mode=test\nfirst()\nlast()'), changed)
assert.ok(changed.includes('| A | B |\n| --- | --- |\n| 重复 | 重复 |'), changed)
console.log('Link syntax, code fence options, and cursor round trips verified')
await richEditor.destroy()

const technicalFixture = 'USD $5. 输入 \u0024x^2\u0024。\n\n$$\n\\frac{1}{2}\n$$\n\n'
  + '::: {.callout-tip title="范围"}\n说明文字。\n:::\n\n继续。\n'
const technical = await Editor.make().enableView(false).config(ctx => {
  ctx.set(defaultValueCtx, technicalFixture)
  ctx.set(preserveSourceCtx, true)
}).use(technicalMarkdown).use(harnessCommonmark).use(gfm).create()
const technicalState = technical.ctx.get(editorStateCtx)
assert.equal(technical.action(getMarkdown()), technicalFixture)
assert.equal(technicalState.doc.child(0).child(1).attrs.tex, 'x^2')
assert.equal(technicalState.doc.child(1).type.name, 'block_math')
assert.equal(technicalState.doc.child(2).type.name, 'callout')
assert.equal(technicalState.doc.child(2).attrs.kind, 'tip')
let caption
technicalState.doc.descendants((node, offset) => { if (node.isText && node.text === '说明文字。') caption = offset })
technical.ctx.set(editorStateCtx, technicalState.apply(technicalState.tr.insertText('已改说明。', caption, caption + 5)))
const technicalResult = technical.action(getMarkdown())
assert.ok(technicalResult.includes('::: {.callout-tip title="范围"}\n已改说明。\n:::'), technicalResult)
assert.ok(technicalResult.includes('USD $5. 输入 $x^2$。'), technicalResult)
assert.deepEqual(spreadsheetRows('姓名\t等级\r\n"小明"\t"A""B"\t\r\n'), [['姓名', '等级', ''], ['小明', 'A"B', '']])
console.log('Math, editable Quarto callouts, and tabular clipboard text verified')
await technical.destroy()
