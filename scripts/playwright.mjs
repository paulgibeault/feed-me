// Loads Playwright for the web checks: from this repo's node_modules (`npm install` at the root; the version is pinned in
// package.json and package-lock.json), or else from NODE_PATH (a node_modules elsewhere that has it). Test-only.
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url); // looks in ../node_modules first, then the NODE_PATH folders
let pw;
try { pw = require('playwright'); } catch (e) {
  console.error('Playwright not found. Run `npm install` (and `npx playwright install webkit chromium`) at the repo root,\n'
    + 'or set NODE_PATH to a node_modules that has it.\n' + e.message);
  process.exit(2);
}
export const { webkit, chromium } = pw;
