import { resolve } from 'node:path';
import { build } from 'esbuild';

await build({
  entryPoints: ['src/main.js'],
  bundle: true,
  platform: 'node',
  format: 'cjs',
  target: 'es2022',
  external: ['obsidian'],
  alias: {
    'htmlparser2': resolve('node_modules/htmlparser2'),
    'markdown-it': resolve('node_modules/markdown-it'),
  },
  outfile: process.argv[2],
});
