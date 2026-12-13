import { build } from 'esbuild'
import { readdir, readFile, writeFile } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'
import { dirname, resolve, join } from 'node:path'

const here = dirname(fileURLToPath(import.meta.url))
const destination = resolve(here, '../HarnessNotesApp/VisualResources')
const check = process.argv.slice(2).includes('--check')
const result = await build({
  absWorkingDir: here,
  entryPoints: ['editor.mjs'],
  outfile: join(destination, 'editor.js'),
  bundle: true,
  format: 'iife',
  target: 'safari17',
  minify: true,
  legalComments: 'inline',
  metafile: true,
  write: false,
})

const packages = new Set()
for (const input of Object.keys(result.metafile.inputs)) {
  const match = /^(.*node_modules\/(?:@[^/]+\/)?[^/]+)\//.exec(input)
  if (match) packages.add(resolve(here, match[1]))
}
const notices = []
for (const folder of packages) {
  const info = JSON.parse(await readFile(join(folder, 'package.json'), 'utf8'))
  const files = (await readdir(folder)).filter((file) => /^(license|licence|copying|notice)(\..+)?$/i.test(file))
  if (files.length === 0) throw new Error(`Missing license for ${info.name} ${info.version}`)
  const contents = await Promise.all(files.sort().map(async (file) => `${file}\n${await readFile(join(folder, file), 'utf8')}`))
  notices.push(`${info.name} ${info.version} (${info.license})\n\n${contents.join('\n')}`)
}
const files = [
  { path: result.outputFiles[0].path, contents: Buffer.from(result.outputFiles[0].contents) },
  {
    path: join(destination, 'ThirdPartyNotices.txt'),
    contents: Buffer.from(notices.sort().join('\n\n----------------------------------------\n\n').trimEnd() + '\n'),
  },
]

for (const { path, contents } of files) {
  if (!check) {
    await writeFile(path, contents)
    continue
  }
  const existing = await readFile(path).catch(error => {
    if (error.code === 'ENOENT') return null
    throw error
  })
  if (!existing || !existing.equals(contents)) {
    console.error(`Outdated editor resource: ${path}. Run npm --prefix EditorWeb run build.`)
    process.exitCode = 1
  }
}
