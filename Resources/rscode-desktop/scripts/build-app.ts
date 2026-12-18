// Build the RSCode app folder (product.json, extension host bundle, built-in
// extensions and the packages they load) for the OHOS HNP. Run from the RSCode
// checkout after port/tools/build-exthost and the VS Code compile.
import { mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { copyAppFiles, displayVersion } from './port/tools/package/app-files.ts';
import { vscodeSrc } from './port/tools/lib/vscode-src.ts';

const root = process.cwd();
const out = process.env.OUT ?? join(root, 'app');
const vscodePackage = JSON.parse(readFileSync(join(vscodeSrc, 'package.json'), 'utf8'));
const prerelease = process.env.PRERELEASE === '1';
const product = {
  ...JSON.parse(readFileSync(join(vscodeSrc, 'product.json'), 'utf8')),
  ...JSON.parse(readFileSync(join(root, 'port/product.json'), 'utf8')),
  version: vscodePackage.version + (prerelease ? '-insider' : ''),
  quality: prerelease ? 'insider' : 'stable',
  // The source tarball has no git metadata; the update feed only needs a value.
  commit: process.env.RSCODE_COMMIT ?? '0'.repeat(40),
  date: new Date().toISOString(),
};
rmSync(out, { recursive: true, force: true });
mkdirSync(out, { recursive: true });
writeFileSync(join(out, 'product.json'), JSON.stringify(product, null, '\t'));
const extensionsDir = process.env.VSCODE_GPUI_EXTENSIONS ?? join(vscodeSrc, 'extensions');
// Bun on OpenHarmony reports platform "openharmony", and its ABI is not Linux:
// built-in extensions resolve universal variants (with a static fallback for
// tools such as tombi that ship no universal package).
const copiedEntries = await copyAppFiles(out, extensionsDir, 'openharmony', 'arm64');
console.log('app built', out, displayVersion(product), 'entries', copiedEntries.size);
