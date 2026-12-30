import { build } from 'esbuild'
import { mkdirSync, copyFileSync } from 'node:fs'

const web = '.build/Web'
mkdirSync(web, { recursive: true })

await build({
  entryPoints: ['src/index.tsx'],
  bundle: true,
  minify: true,
  format: 'iife',
  platform: 'browser',
  target: ['safari26'],
  legalComments: 'eof',
  loader: { '.wgsl': 'text', '.png': 'dataurl' },
  outdir: web,
})

copyFileSync('src/index.html', web + '/index.html')
