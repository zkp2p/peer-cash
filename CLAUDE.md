# @zkp2p/cash - contributor guide

Peer Cash is an offramp-only SDK: route Relay-supported EVM assets or NEAR
Intents 1Click external deposits into Base USDC, then cash out Base USDC to
fiat at the live Chainlink oracle market rate (0% spread, always). It is a thin
facade over the published `@zkp2p/sdk` plus source-provider adapters. Minimal
is judged at the API surface, not the dependency tree.

## Ground rules

- **Offramp only.** `cashout` is the only mutating product verb. No onramp
  vocabulary anywhere in code, types, or docs.
- **Base USDC is the only destination.** The default path is same-chain Base
  USDC. Source assets come from Relay SDK metadata and quote execution; do not
  add static chain/token allowlists. High-level cash-out examples use
  `EXACT_INPUT`: `amount` is source-token base units, and `source.amount` is
  Relay's guaranteed minimum Base USDC output and the exact deposit amount,
  not the route's actual output.
- **No rate control.** `spreadBps: 0` is a constant, not a parameter. The API
  must remain physically unable to express rate/spread configuration,
  buyer-side operations, disputes, SAR, vaults/DRM, or corridor gating.
- **`estimate`, never `quote`.** There is no committed rate; the binding rate
  resolves at the Chainlink oracle when a buyer fills. Anything that implies a
  locked price is a bug.
- **ETA is indexer-derived.** `estimate().eta` is `{ seconds, label }` backed
  by rolling 30-day data from deposit creation to first fill. Do not use
  signal-to-fulfillment latency as the ETA.
- **Serializable wire types.** Every public wire type has a zod schema and
  JSON codec in `src/codecs/`. New public types must ship with both.
- **One unwind verb.** `withdraw(depositId)` is state-aware (prunes expired
  intents first when needed). Never split it back into cancel/recover.
- **Source recovery is explicit.** Preserve Relay request IDs and chain-aware
  transaction hashes. A completed route followed by a failed Base cashout
  retries Base-only; a submission without a hash or an unknown Base receipt
  must be inspected before any resubmission.
- **External deposits stay external.** NEAR Intents returns a signed origin
  deposit address/memo. The caller persists it and sends once with the origin
  wallet; Peer Cash validates quote echoes and tracks status but never pretends
  a viem signer can execute Zcash. Browser JWTs stay behind same-origin proxies.
- **Payee attestation is registration-scoped.** Wise and PayPal require an
  identity attestation for a new registration. The SDK accepts but does not
  mint it; first-party Peer web obtains it through the Peer TEE browser
  extension. A previously registered bare handle can be reused.
- **Cash-outs never configure a whitelist or group.** This applies to every
  payout platform and environment. The Peer Pay merchant group is retired;
  never attach it, recreate it, manage its membership, or use membership as a
  staking exemption. Venmo and PayPal retain the protocol's default dispute
  protection. Cash App is non-chargebackable and does not require
  dispute-protection stake. `createDeposit` calls pass
  `enableTrustedGroupBypass: false` explicitly rather than relying on the SDK default.
- **Environment owns curator routing.** Preproduction defaults to
  `https://api-preprod.zkp2p.xyz`, staging to
  `https://api-staging.zkp2p.xyz`; retain explicit `curatorUrl` overrides.
- **The chain is the database.** No storage layer. Orders derive from the
  indexer by `depositId`; resumability from the id alone is an invariant.

## Layout

- `src/engine/` — pure, deterministic logic (state derivation, deposit-param
  construction, receipt parsing). No I/O. Ported from the reviewed reference
  implementation; keep it dependency-light and fully unit-tested.
- `src/client/` — `createCashClient` facade over a read-only `Zkp2pClient`,
  Relay and NEAR Intents source routing, the verbs, typed errors.
- `src/codecs/` — zod schemas + JSON (de)serialization for every wire type.
- `src/tools/` — JSON-schema tool manifest of the verbs for agent runtimes.
- `src/react/` — optional hooks (`useEstimate`, `useCashout`, `useOrder`,
  `useOrders`). React is an optional peer dep; nothing outside `src/react/`
  may import it.

## Commands

bun is the package manager. `bun run ci` is the full gate:
typecheck → lint → format:check → test → production audit → build → packed
artifact compatibility check. Run it before every commit that touches `src/`.
GitHub Actions runs the identical gate (`bun install --frozen-lockfile && bun
run ci`) on Node 22; a PR is mergeable only when it is green.

## Gates

- The `Required` CI job aggregates every PR job (`ci` and the
  `App Clip typecheck` of `demo/appclip-sar-demo` with its own frozen
  install); it must be green, and a failed or cancelled job blocks merge.
  Trust CI for repo state.
- `.husky/pre-commit` runs lint-staged on staged files only: prettier write +
  restage, ESLint with zero warnings, and one incremental `tsc --noEmit` per
  affected TypeScript project. `demo/appclip-sar-demo` has its own
  `lint-staged.config.mjs` and tsconfig; run `bun install --frozen-lockfile`
  there before committing demo changes. Staged `examples/onchain-demo` files
  are formatted and linted too, despite the root ignores. After lint-staged,
  `scripts/typecheck-staged-deletions.sh` typechecks the staged index for
  each project (root, demo) that loses a TS/JS/JSON path, including a
  rename's old path. Never use `--no-verify`.
- Prefer lint/type checks; unit-test real logic, not mock call assertions.

## Testing

`test/` uses vitest. The engine has golden-file coverage: every state
transition, partial fills, dust. Client verbs are tested against mocked
`Zkp2pClient` surfaces. Never call live networks from unit tests; the staging
regression lives in `scripts/verify-staging.ts` and runs maker-side only.

## Pull requests

- Branch as `type/short-description`; commit and PR titles use conventional
  prefixes (`feat:`, `fix:`, `docs:`, `chore:`, `chore(deps):`).
- When the public surface changes, update every consumer-facing artifact in
  the same PR: the README verb table, `AGENTS.md`, `llms.txt`,
  `skills/peer-cash-integration/SKILL.md`, `examples/`, and the codecs
  (`src/codecs/` schema + JSON codec + tests). Doc drift is a defect, not a
  follow-up.
- `AGENTS.md` is the _shipped integrator manual_ for agents using the package;
  this file (`CLAUDE.md`) is the contributor entry point. Keep that split.

## Dependency policy

- `@zkp2p/sdk` is pinned exact and adopted deliberately via its own PR
  (`chore(deps): bump @zkp2p/sdk to X.Y.Z`). Run `bun outdated --latest` so
  compatible majors are not hidden by existing ranges, explain every hold,
  then update and run `bun run ci`.
- viem is a peer dependency (`>=2.37.3 <3`); never move it into
  `dependencies`. React stays an optional peer, and nothing outside
  `src/react/` may import it.
- Keep `@types/node` aligned with CI's Node major and `@eslint/js` aligned with
  ESLint. Hold a toolchain major until the surrounding toolchain supports it;
  a version bump the gate cannot verify is not an upgrade.

## Releasing and publishing

1. Release PRs are titled `chore: release @zkp2p/cash X.Y.Z` and change only
   the `version` field in `package.json`. Pre-1.0 semver: minor for breaking
   surface changes, patch otherwise; release candidates use `-rc.N`. There are
   no git tags and no changelog file - history lives in the PR titles.
2. Merge to `main`, then dispatch `.github/workflows/publish-cash.yml` from
   `main`: `gh workflow run publish-cash.yml --ref main -f version=X.Y.Z`.
   The workflow requires an exact matching, unpublished package version and
   runs `bun install --frozen-lockfile && bun run ci`. `PACK_DESTINATION` makes
   the pack check retain its one verified tarball for the publish job.
3. Stable versions default to `latest`; prereleases default to their first
   identifier (`0.8.0-rc.0` → `rc`). Override with `-f dist_tag=next` (lowercase
   letters, digits, hyphens; starts with a letter; cannot be a version/range).
   A prerelease on `latest` requires both `-f dist_tag=latest` and
   `-f allow_prerelease_latest=true`.
4. Publishing uses npm trusted publishing (GitHub OIDC) in the `npm-publish`
   environment on GitHub-hosted Ubuntu, Node 24, and npm 11.9.0, with public
   provenance. There are no npm tokens. Local `npm publish` is rejected by
   npm's require-2FA/disallow-tokens policy; use this workflow only.
5. Check the workflow result and verify with
   `npm view @zkp2p/cash@X.Y.Z version` and
   `npm view @zkp2p/cash dist-tags.<tag>`. The job polls both for up to 10 minutes.
   If publication succeeded but verification failed, inspect these reads;
   rerunning will reject an already-published version. OIDC cannot move an
   existing version's tag: a human must use
   `npm dist-tag add @zkp2p/cash@X.Y.Z latest` with passkey 2FA (including rc
   promotion). Do not add a token-based recovery path.
6. The packed artifact ships exactly the package.json `files` allowlist:
   `dist/`, `docs/`, `examples/`, `skills/`, `AGENTS.md`, `README.md`,
   `LICENSE`, `llms.txt`. `scripts/check-packed-package.ts` (part of
   `bun run ci`) fails if a required file is missing or a forbidden one
   (`test/`, `scripts/`, lockfiles, `.env*`) leaks in.

One-time setup after this PR merges: a human creates the GitHub environment
`npm-publish` in `zkp2p/peer-cash`, restricts it to `main`, and configures the
trusted publisher with
`npm trust github @zkp2p/cash --file publish-cash.yml --repo zkp2p/peer-cash --env npm-publish --allow-publish`.
The workflow filename and environment must match exactly; no npm secret is
needed in GitHub. Agents hand off dispatch or npm administration unless the
user explicitly authorizes those actions.
