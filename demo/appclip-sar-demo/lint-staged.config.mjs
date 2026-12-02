// Pre-commit tasks for this separately installed package (run from this
// directory by the root .husky/pre-commit). Install it first with
// `bun install --frozen-lockfile` here; tsc resolves to this package's pinned
// TypeScript and checks this tsconfig.json, never the root project.
//
// Only staged files are touched. The root ESLint config and .prettierignore
// exclude demo/, so ESLint needs --no-ignore and Prettier uses this package's
// .gitignore (dist/, .vercel, env files) as its ignore path. The root
// .prettierrc.json still applies.
const format = 'prettier --write --ignore-path .gitignore';
const typecheck = () =>
  'tsc --noEmit --incremental --tsBuildInfoFile node_modules/.cache/lint-staged/tsconfig.tsbuildinfo';

export default {
  '*.{ts,tsx,mts,cts,js,mjs,cjs}': [format, 'eslint --max-warnings 0 --no-ignore'],
  '*.{json,md,css,html,yml,yaml}': format,
  '{*.{ts,tsx,mts,cts},tsconfig.json}': typecheck,
};
