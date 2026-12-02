// Staged-only pre-commit gate (run by .husky/pre-commit). lint-staged hides
// unstaged hunks while tasks run and re-stages formatter writes, so partially
// staged files are checked and committed exactly as staged.
//
// Each staged file uses its closest lint-staged config: files under
// demo/appclip-sar-demo/ go to that package's own config and TypeScript
// project. tsc runs once per project as an incremental project check (no file
// arguments, which would bypass tsconfig.json), and only when a TypeScript
// source or tsconfig.json is staged.
//
// examples/onchain-demo ships in the npm tarball, so it gets no config file of
// its own. The root ESLint/Prettier ignores exclude it (the generic globs below
// are no-ops for its files); the dedicated globs lint it with --no-ignore and
// format it with its own .gitignore as the Prettier ignore path.
const lint = 'eslint --max-warnings 0 --no-warn-ignored';
const onchainDemoFormat = 'prettier --write --ignore-path examples/onchain-demo/.gitignore';
const typecheck = () =>
  'tsc --noEmit --incremental --tsBuildInfoFile node_modules/.cache/lint-staged/tsconfig.tsbuildinfo';

export default {
  '*.{ts,tsx,mts,cts,js,mjs,cjs}': ['prettier --write', lint],
  '*.{json,md,yml,yaml}': 'prettier --write',
  // One glob for every TypeScript input, so staging tsconfig.json together
  // with sources still runs a single tsc.
  '{*.{ts,tsx,mts,cts},tsconfig.json}': typecheck,
  'examples/onchain-demo/**/*.{js,mjs,cjs}': [
    onchainDemoFormat,
    'eslint --max-warnings 0 --no-ignore',
  ],
  'examples/onchain-demo/**/*.{json,md,html,css}': onchainDemoFormat,
};
