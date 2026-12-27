// Bundles the website's scrimmage lineup code (src/constants.js) into one
// file the iPhone app runs, so both make the same boards from one source.
// After changing generateScrimmageBoard or repairScrimmageBoard, run:
//   node scripts/build_scrimmage_engine.mjs
// src/scrimmageEngine.test.js fails if the app's copy is out of date.
import { build } from 'esbuild'
import { writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import path from 'node:path'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
export const enginePath = path.join(root, 'ios/App/App/Native/scrimmage-engine.js')

export async function buildEngine() {
  const out = await build({
    stdin: { contents: 'export { generateScrimmageBoard, repairScrimmageBoard } from "./src/constants.js"', resolveDir: root },
    absWorkingDir: root, bundle: true, write: false, format: 'iife', globalName: 'ROPScrimmage', target: 'es2020', charset: 'utf8',
    banner: { js: '// Made by scripts/build_scrimmage_engine.mjs from src/constants.js. Do not edit.' },
    plugins: [{
      // Only pure functions are used; nothing from React or the database client.
      name: 'no-outside-code',
      setup(b) {
        b.onResolve({ filter: /^react$|supabase\.js$/ }, a => ({ path: a.path, namespace: 'empty', sideEffects: false }))
        b.onLoad({ filter: /.*/, namespace: 'empty' }, () => ({ contents: 'export const useState=0,useEffect=0,teamLocalToScheduledAt=0' }))
      },
    }],
  })
  return out.outputFiles[0].text
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  writeFileSync(enginePath, await buildEngine())
  console.log('Wrote ' + path.relative(root, enginePath))
}
