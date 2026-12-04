# @zkp2p/cash - agent integration manual

> This file is the shipped manual for agents **using** the package. To
> contribute to the SDK itself (layout, ground rules, CI, releasing), start at
> [CLAUDE.md](https://github.com/zkp2p/peer-cash/blob/main/CLAUDE.md).

**New integrations start with `@zkp2p/sdk`** (`createPeer()` and
`peer.sell()`, pinned to `0.16.0-rc.1`; see the README). Use this manual for
existing `@zkp2p/cash` installs or for features only Cash has: Relay and NEAR
Intents source routing, App Clip account connection, receipt-linking helpers,
codecs, React hooks and the agent tool manifest.

You are integrating Peer Cash: an offramp that routes Relay-supported EVM
assets or NEAR Intents 1Click external deposits into Base USDC, then converts
Base USDC to fiat (Venmo, Revolut, Wise, Alipay, Zelle, ...) at a zero-spread
oracle market rate. Every corridor, including Alipay/CNY and UPI/INR, binds
the Base oracle at intent signal. The user whose USDC you
manage is the **maker**; a buyer pays them fiat and proves it with TEE-TLS; the
protocol releases the USDC. Funds are held by the protocol, and only the maker
can withdraw an unmatched deposit.

## Decision tree: pick your entry point

1. **You control a signer in-process** (any viem `WalletClient`, including a
   local or externally connected EOA) → use `cashout()` / `topUp()` /
   `withdraw()` directly. No Privy wallet is required.
2. **Signing happens elsewhere** (AA bundler, policy engine, custody service,
   human approval step) → use `prepare()` / `prepareTopUp()` /
   `prepareWithdraw()`. Each returns unsigned `txs[]`
   (`{ to, data, value, chainId }`) plus same-index `steps[]` labels; inspect
   the plan, submit the transactions in order, and wait for each receipt. After
   `createDeposit` confirms, pass its receipt to `finalizePreparedCashout()` and
   persist the returned `depositId`. Cash-outs never configure a whitelist or
   group; no policy follow-up is required.
3. **You are a tool-use host** (MCP server, CLI) → import the manifest from
   `@zkp2p/cash/tools` and map the tool names to the verbs above. Base-USDC
   mutating tools return unsigned transactions. `cash_source_quote` is a quote,
   not an execution tool; the host must execute and confirm Relay through its
   signer/runtime, use `cash_source_status` to monitor it, then call the
   Base-USDC `cash_cashout` tool. For NEAR Intents, persist
   `cash_near_intents_quote`, fund its deposit address externally exactly once,
   and poll `cash_near_intents_status` to `SUCCESS` before the Base cash-out.
   Never pass `source` into `prepare()`.

Every transaction (including approves) carries ERC-8021 attribution:
`peer-cash`, then optional `peer-ref-XXXXXX` from the six-character
`referralCode`, then the optional `brand` code, then any analytics-only
`referrer` codes, then the Base builder code. The namespaced referral marker
gives its Peer Privy wallet the direct deposit-level integration share instead
of applying maker L1/L2. `brand: { label, logoUrl }` emits
`peer-brand:<label>|<logoUrl>`, which Peer's order books show on the deposit:
display only, never proof of who created it. An invalid brand throws
`INVALID_BRAND` when the client is created.

**Platform caveats:**

- **Cash-outs never configure a whitelist or group**, including Venmo and
  PayPal. Signed `cashout()` returns after the deposit confirms. For `prepare()`,
  submit the returned transactions and finalize the confirmed deposit receipt.
  Any viem EOA works; Privy is not required. Venmo and PayPal retain the
  protocol's default dispute protection without a group-based staking exemption.

- **Cash App is non-chargebackable** and does not require dispute-protection stake.

- **X Money supports USD.** Use `platform: 'xmoney'` and a receiving X username
  with X Money enabled. Raw string payees accept a leading `@` and normalize to
  the bare lowercase handle; structured `offchainId` values must already be
  normalized. Curator verifies X account existence, but not X Money enrollment.
  No identity attestation is required.

- **Alipay** carries `requiresIdentityAttestation: true`. A new curator
  registration needs a signed maker identity attestation this SDK cannot mint
  (first-party Peer web obtains it through the Peer TEE browser extension).
  An already-registered handle can be reused with bare payee data. A new handle
  without its attestation fails with `PAYEE_VERIFICATION_REQUIRED` before funds
  move on-chain. PayPal.Me usernames and Wisetags can be registered directly.
- **Venmo, Revolut, Cash App, Monzo** validate the handle against the live
  platform at registration - the account must exist. The rest (Zelle, Chime,
  etc.) are format-checked only. Match handles to the `payeeHint`.
- **UPI is available in every environment without a rollout flag.** Any valid UPI ID from any bank can receive; there
  is no seller bank login, extension, identity attestation, or prior
  registration flow. Buyers pay and verify through Amazon Pay using standard UPI.

## The loop

```ts
import { createCashClient, usdc, isCashError } from '@zkp2p/cash';

const cash = createCashClient({ environment: 'production' });

// 1. Discover - Base USDC default path is sync.
const caps = cash.capabilities();
// Optional: live Relay EVM source chains/tokens.
const relayCaps = await cash.capabilities({ includeRelaySources: true });
// Optional: live NEAR Intents 1Click external-deposit assets.
const nearCaps = await cash.capabilities({ includeNearIntentsSources: true });

// 2. Estimate - idempotent, cacheable, no side effects. Includes rolling ETA.
const est = await cash.estimate({ amount: usdc(500), currency: 'EUR' });

// Progressive UI: do not let indexer-backed history hold up the oracle rate.
const rateOnly = await cash.estimate({ amount: usdc(500), currency: 'EUR' }, { includeEta: false });

// Optional: raw demand + speed evidence per offered pair or sorted currency set.
const stats = await cash.fillStats();
console.log(stats['revolut:EUR+GBP+USD']);

// 3. Execute.
const { depositId } = await cash.cashout(
  {
    amount: usdc(500),
    receive: { platform: 'revolut', currency: 'EUR', payee: 'revtag' },
  },
  { signer },
);

// Faster matching: one Revolut method, three live-oracle currency options.
const multiCurrency = await cash.cashout(
  {
    amount: usdc(500),
    receive: {
      platform: 'revolut',
      currencies: ['EUR', 'GBP', 'USD'],
      payee: { offchainId: 'revtag' },
    },
  },
  { signer },
);

// Widest reach: several platforms on one order (each platform at most once);
// the buyer picks the leg they can pay. Read capability pricing per corridor.
const multiPlatform = await cash.cashout(
  {
    amount: usdc(500),
    receive: [
      { platform: 'chime', currency: 'USD', payee: '$handle' },
      { platform: 'revolut', currencies: ['EUR', 'GBP'], payee: { offchainId: 'revtag' } },
    ],
  },
  { signer },
);

// 4. Persist depositId ↔ your user. That row is the entire integration state.

// 5. Drive the lifecycle from nextActions - no heuristics.
const order = await cash.order(depositId);
if (order.nextActions.includes('withdraw') && shouldUnwind) {
  await cash.withdraw(depositId, { signer });
} else if (order.nextActions.includes('wait')) {
  // poll again later, or `for await (const o of cash.watch(depositId))`
}
```

Signed source route (exact-input cash-out):

```ts
const routed = await cash.cashout(
  {
    amount: sourceAmount, // source-token base units
    source: {
      chainId: sourceChainId,
      currency: sourceToken,
      tradeType: 'EXACT_INPUT',
    },
    receive,
  },
  { signer, sourceSigner },
);

// Guaranteed minimum Base USDC and exact order deposit amount, not actual route output.
console.log(routed.source?.amount);
console.log(routed.source?.transactions?.origin, routed.source?.transactions?.destination);
```

External-deposit source route (NEAR Intents / Zcash example):

```ts
const quote = await cash.quoteNearIntentsSource({
  sourceAsset: 'nep141:zec.omft.near',
  amount: usdc(1), // EXACT_OUTPUT is denominated in Base USDC units
  recipient: signer.account.address,
  refundTo: transparentZcashAddress,
  tradeType: 'EXACT_OUTPUT',
  deadline: new Date(Date.now() + 3 * 60_000).toISOString(),
});
persist(quote); // do this before the origin send
const txHash = await zcashWallet.send(quote.depositAddress!, quote.inputAmount);
await cash.submitNearIntentsDeposit({
  depositAddress: quote.depositAddress!,
  ...(quote.depositMemo ? { depositMemo: quote.depositMemo } : {}),
  txHash,
});
const route = await cash.nearIntentsStatus({
  depositAddress: quote.depositAddress!,
  ...(quote.depositMemo ? { depositMemo: quote.depositMemo } : {}),
  expectedQuote: quote,
});
// Reconcile the Base receipt/output when route.status === 'SUCCESS', then cash out Base-only.
```

## Rules that prevent wrong behavior

- **Respect the declared binding point.** `estimate()` is
  `kind: 'oracle-estimate'` with `binding: 'intent-signal'` for every currency.
  The estimate is approximate; each buyer's signal binds the live oracle rate.
- **Do not invent an ETA.** Use `estimate().eta`: `{ seconds, label }` backed
  by the same rolling 30-day, intent-attributed pair sample as `fillStats()`,
  measured from deposit creation to first fill. Use `order.explain()` for live
  order state. For progressive UIs, call `estimate(..., { includeEta: false })`
  and load `fillStats()["platform:CURRENCY"]` separately. The SDK caches the
  raw snapshot for 15 minutes, but never substitutes another pair's data.
- **Do not hardcode Relay source assets.** Use Relay SDK-backed EVM
  `capabilities({ includeRelaySources: true })` and `cashout({ source, ... })`.
  Destination is always Base USDC. Non-Base source chains require
  `sourceSigner`. Use `EXACT_INPUT` in high-level cash-out flows so `amount`
  remains source-token base units. `source.amount` is Relay's guaranteed
  minimum output and the exact Base USDC deposit amount.
- **Treat NEAR Intents as an external-deposit route.** Discover asset ids with
  `capabilities({ includeNearIntentsSources: true })`. Persist the signed quote,
  deposit address, optional memo, and deadline before sending. Browser code
  uses a same-origin proxy so the 1Click JWT remains server-side. Never reuse
  an expired route or resend after an uncertain wallet submission.
- **A failed NEAR deposit notification is not a failed send.** Retry only
  `submitNearIntentsDeposit()` with the same address and hash; 1Click also
  detects source deposits on-chain. Wait for `nearIntentsStatus()` `SUCCESS`
  and reconcile its destination evidence before a Base-only cash-out.
- **Use a nonce-managed source signer for routed cashouts.** Relay routes
  with more than one source-chain transaction (approve, then route) are
  refused preflight with `SOURCE_NONCE_MANAGER_REQUIRED` on plain local
  accounts - create the source signer with
  `privateKeyToAccount(pk, { nonceManager })`. Browser (`json-rpc`) wallets
  are unaffected.
- **Persist source evidence.** A routed result carries `requestId`, flat
  `txHashes`, and chain-aware `transactions.origin` / `.destination` arrays.
- **Never repeat a completed or uncertain route.** On `SOURCE_EXECUTION_FAILED`,
  inspect its Relay request and transaction recovery evidence. A failed
  approval-only route can sit in `relayStatus` `waiting` indefinitely - decide
  from the recovery payload and origin transactions, never by waiting for a
  terminal Relay status. On
  `SOURCE_ROUTE_COMPLETED_CASHOUT_FAILED`, retry without `source` using
  `BigInt(err.recovery.amount)`. On `SOURCE_CASHOUT_SUBMISSION_UNKNOWN`, inspect
  Base wallet activity and `orders(err.recovery.depositor)`. On
  `SOURCE_CASHOUT_STATUS_UNKNOWN`, inspect
  `err.recovery.depositTxHash`; do not submit again until its receipt is known.
- **Never resubmit an unknown Base transaction.**
  `TRANSACTION_SUBMISSION_UNKNOWN` means a call returned no hash but may have
  broadcast; follow its recovery action and inspect wallet/protocol state.
  `TRANSACTION_STATUS_UNKNOWN` means the returned hash may already have
  succeeded. Inspect `err.recovery.transactionHash` first.
- **`ORDER_NOT_FOUND` seconds after `cashout()` is indexer lag**, not a lost
  deposit. The tx receipt you hold is the truth. Retry; `watch()` absorbs
  this automatically.
- **Unwind with `withdraw()` only.** It is state-aware (prunes expired
  intents first). Do not call escrow functions directly. Partial withdrawals
  increment `returnedAmount`; `totalAmount` is historical and never shrinks.
- **Read fills as receipts.** `fiatOwed` is the buyer's obligation at the
  locked rate; after the proof, `fiatPaid`/`paymentId`/`releasedAmount` are
  the verified outcome. Reconcile against those, not your own math.
- **Check the buyer during `matched`.** `buyer(address)` (tool: `cash_buyer`)
  returns their fulfilled/pruned history and success rate - surface it
  instead of a raw address.
- **Serialize with the codecs.** `orderToJson`/`orderFromJson` etc. round-trip
  bigints losslessly and re-attach `explain()`. Plain `JSON.stringify` on a
  live object throws on bigints.
- **Environment selects the curator.** Preproduction defaults to
  `https://api-preprod.zkp2p.xyz`; staging defaults to
  `https://api-staging.zkp2p.xyz`. Use `curatorUrl` only for an explicit
  override.

## Error → remediation table

Every `CashError` carries `code`, `retryable`, `remediation`. Behavior:

| Code                                    | Retryable | Agent action                                                                       |
| --------------------------------------- | --------- | ---------------------------------------------------------------------------------- |
| `ORACLE_UNSUPPORTED_CURRENCY`           | no        | Re-pick currency from `capabilities()`                                             |
| `ORACLE_READ_FAILED`                    | yes       | Retry the read through a healthy Base RPC; do not present a cached value as live   |
| `UNSUPPORTED_PLATFORM`                  | no        | Re-pick platform from `capabilities()`                                             |
| `UNSUPPORTED_PLATFORM_CURRENCY`         | no        | Use a currency listed for that platform                                            |
| `AMOUNT_BELOW_MINIMUM`                  | no        | Raise amount (hard floor $0.01, recommended at least 1 USDC)                       |
| `INVALID_INTENT_AMOUNT_RANGE`           | no        | Use a positive min, max at least min, and max no greater than amount               |
| `INVALID_PAYOUT_CURRENCIES`             | no        | Pass one or more unique currencies listed for the platform                         |
| `INVALID_PAYOUT_PLATFORMS`              | no        | Pass one leg or an array of legs, using each platform at most once                 |
| `PAYEE_VERIFICATION_REQUIRED`           | no        | Verify a new Alipay payee through Peer web or reuse its registered handle          |
| `PAYEE_REGISTRATION_FAILED`             | yes       | Validate against `payeeHint`, then retry                                           |
| `SOURCE_ROUTE_UNSUPPORTED_IN_PREPARE`   | no        | Execute Relay with a signer first, then prepare a Base-USDC cashout                |
| `SOURCE_RECIPIENT_MISMATCH`             | no        | Route Base USDC to the cashout depositor                                           |
| `SOURCE_CAPABILITIES_FAILED`            | yes       | Retry discovery or fall back to Base USDC                                          |
| `SOURCE_QUOTE_FAILED`                   | yes       | Refresh capabilities and request a new canonical Base-USDC quote                   |
| `SOURCE_NONCE_MANAGER_REQUIRED`         | no        | Preflight; recreate the source signer with viem's `nonceManager`, then quote again |
| `SOURCE_EXECUTION_FAILED`               | no        | Inspect source transactions and Relay status before any retry                      |
| `SOURCE_DEPOSIT_SUBMISSION_FAILED`      | yes       | Retry only the 1Click notification; never resend source funds                      |
| `SOURCE_STATUS_FAILED`                  | yes       | Retry only the status read                                                         |
| `SOURCE_ROUTE_COMPLETED_CASHOUT_FAILED` | no        | Do not route again; retry Base-only with `recovery.amount`                         |
| `SOURCE_CASHOUT_SUBMISSION_UNKNOWN`     | no        | Inspect Base activity and orders; prove no deposit exists before retrying          |
| `SOURCE_CASHOUT_STATUS_UNKNOWN`         | no        | Inspect `recovery.depositTxHash`; do not resubmit while its receipt is unknown     |
| `INSUFFICIENT_TOKEN_BALANCE`            | no        | Fund the required token amount, then retry                                         |
| `ALLOWANCE_NOT_VISIBLE`                 | yes       | Approval mined but a stale RPC hid it; retry after it becomes visible              |
| `TRANSACTION_REJECTED`                  | yes       | Retry when ready and approve the wallet request                                    |
| `TRANSACTION_FAILED`                    | no        | Inspect the failed/reverted call before another action                             |
| `TRANSACTION_SUBMISSION_UNKNOWN`        | no        | Inspect Base wallet/protocol state and the recovery action before any resubmission |
| `TRANSACTION_STATUS_UNKNOWN`            | no        | Inspect `recovery.transactionHash` before resubmitting                             |
| `DEPOSIT_RESOLUTION_FAILED`             | no        | Inspect the confirmed Base receipt and recover the id from `DepositReceived`       |
| `INVALID_DEPOSIT_ID`                    | no        | Use the exact id returned by `cashout()`                                           |
| `ORDER_NOT_FOUND`                       | yes       | Retry through immediate indexer lag; otherwise verify the id                       |
| `INDEXER_LAG`                           | yes       | Retry after a few seconds                                                          |
| `INDEXER_UNAVAILABLE`                   | yes       | Retry only the failed read; keep the id/owner and never repeat a transaction       |
| `ACTIVE_INTENT_BLOCKS_WITHDRAWAL`       | yes       | Wait for fill/expiry, or withdraw only the unlocked amount                         |
| `INSUFFICIENT_AVAILABLE_FUNDS`          | yes       | Lower the partial withdrawal amount                                                |
| `NOTHING_TO_WITHDRAW`                   | no        | Order is terminal; reconcile records                                               |
| `ORDER_NOT_ACTIVE`                      | no        | Start a new cashout instead of topping up                                          |
| `SIGNER_REQUIRED`                       | no        | Provide a signer or use a Base-USDC prepare path                                   |
| `SIGNER_CHAIN_MISMATCH`                 | no        | Switch to the required chain and refresh any Relay quote before retrying           |
| `SIGNER_CHAIN_UNAVAILABLE`              | yes       | Reconnect the wallet and prove its chain before retrying                           |
| `WATCH_TIMEOUT`                         | yes       | Resume `watch(depositId)` later                                                    |
| `ESCROW_PAUSED`                         | yes       | Back off; existing funds remain withdrawable                                       |

`isCashError(err)` narrows unknown errors; `err.toJSON()` is safe for logs
and tool results.

## Verification checklist (staging, maker-side only)

Prove your integration against `environment: 'staging'` with a funded test
wallet. Never wait on a buyer - buyer-side is out of your scope:

1. `cashout()` a small amount (1–2 USDC) → capture `depositId` and `txHash`.
2. `order(depositId)` shows `awaiting-buyer` (retry through indexer lag).
3. `orders(owner)` includes the deposit.
4. `withdraw(depositId)` → transaction succeeds.
5. `order(depositId)` shows `returned`; wallet balance is restored minus gas.

If step 4 ever fails with funds stuck, stop and escalate - do not retry
blindly.

UPI/INR and Alipay/CNY use ZKP2P-operated AggregatorV3-compatible feeds on Base,
through the SDK's Chainlink oracle adapter with `invert: true` and zero spread.
The SDK feed catalog supplies the addresses and determines oracle availability;
Cash adds no currency exceptions. Estimates read through the normal Base
`transport` / `rpcUrl`; deposits float until each buyer signals an intent.
UPI is available in production, preproduction, and staging without a feature flag.

## Optional Cash App and PayPal account connection

This is the connection Peer Payouts uses. The seller connects a Cash App or
PayPal account in the Peer App Clip on iPhone, or in the installed Peer app on
Android. Curator verifies the account and stores the seller credential. A
connection never moves funds or starts a cash-out, and `cashout()` never
requires one.

```ts
const link = await cash.prepareSarConnect({
  platform: 'cashapp', // or 'paypal' with paypalEmail (and optional identityActionType)
  payeeHandle: '$alice',
  returnUrl: 'https://checkout.example.com/connected',
});
// Persist the link (preparedSarConnectToJson), then show it:
const href = sarConnectUrlFor(link, detectSarConnectDevice());
const result = await cash.waitForSarConnect(link); // connected | cancelled | expired
```

- `prepareSarConnect(input)` calls Curator's wallet-free
  `POST /v2/sar/connections/checkout`. Pass
  `{ privyAccessToken, callerAddress }` as the second argument for the
  wallet-owned `POST /v2/sar/connections`, which associates the connection with
  that seller's Peer maker profile.
- `link.url` is the App Clip URL exactly as Curator returned it. Use it in
  iPhone Safari and in desktop QR codes. `link.appUrl` carries the same request
  on `/connect`, which opens the installed Peer app on Android and in other iOS
  browsers. `sarConnectUrlFor(link, detectSarConnectDevice())` picks between
  them.
- `getSarConnectStatus(link)` reads the session with the request id as a
  Bearer token. It returns `expired` on 401/410 and throws
  `SarConnectError('mismatch')` when the session's state, environment, account
  or return URL differ from the link. `waitForSarConnect(link)` polls every 3s
  and returns `connected` only after `isSarConnected(account)` confirms the
  credential with Curator's account status. `cancelSarConnect(link)` cancels a
  pending link but never undoes a submitted credential.
- Cash App takes a cashtag: one leading `$` and surrounding spaces are removed,
  it is lowercased, and it must be 1-20 letters or digits. Cash App is USD
  only. PayPal takes the PayPal username (one leading `@` removed, then
  lowercase letters, digits, `.`, `_` or `-`) and requires `paypalEmail`. Set
  `identityActionType: 'register_business_paypal'` for a Business account;
  Personal is the default. These rules mirror Curator's
  `sarConnectionAccount.ts`; `bun run check:curator-sar` compares them with a
  live Curator.
- Each integrator's `returnUrl` origin must be on the Curator environment's
  `SAR_CONNECT_RETURN_ORIGINS` and CORS lists. Otherwise create fails with
  `SarConnectError('invalid_return_url')`. Ask Peer to approve each origin per
  environment.
- `requestId` is a 15-minute capability. Keep it out of logs and analytics.
  Treat `sarState` and `sarStatus` on the callback as hints, and re-read status.
  Prepared links and results have `preparedSarConnectToJson/FromJson` and
  `sarConnectResultToJson/FromJson` codecs. See `examples/sar-connect.ts`.

## Optional X Money receipt linking

`prepareXMoneyConnect(handle, { returnUrl }?)` registers an X username and returns
`{ payeeDetails, payeeUsername, url }`. From a separate click, call
`openXMoneyConnect(link)`. Native apps open `link.url` themselves. Re-check
`isXMoneyConnected(link.payeeDetails)` on return or dismissal; only an active
Gmail, Outlook or iCloud Mail credential counts as linked. Status errors reject.

The hosted `/connect/xmoney` page must be deployed before enabling the flow.
Enable X Money email notifications and receive a payment before connecting.
The signed receipt must match the registered X account. Account identity stays
in the URL fragment; partners never receive mailbox tokens or passwords.
`XMoneyConnectError.code` preserves hosted errors. Configure branding through
`createCashClient({ environment, xmoney: { appearance, popup } })`.
Re-prepare when the username changes. Cash-out does not require linking.
Prepared links and results have `preparedXMoneyConnectToJson/FromJson` and
`xMoneyConnectResultToJson/FromJson` codecs.

## Optional Venmo receipt linking

Offer this separately; `cashout()` and `prepare()` never require or invoke it.
Run `cash.prepareVenmoGmailConnect(handle)` when the user selects Venmo, then
call `cash.openVenmoGmailConnect(link.payeeDetails)` directly from a separate
button click. Re-prepare when the selected handle changes. Use
`cash.isVenmoGmailConnected(link.payeeDetails)` after returning from a mobile
tab or an ambiguous closure; service errors reject, and any active Gmail,
Outlook or iCloud Mail credential counts as connected (`@zkp2p/sdk` 0.14.7
`isMailboxSellerCredentialType`). Persist the hash with its environment and user.

For native apps, use `prepareVenmoGmailConnect(handle, { returnUrl })` and
open `link.url` with Expo's `openAuthSessionAsync(link.url, returnUrl)`.
Register the scheme in your app binary; no registration with Peer is needed.
Peer appends no data to the callback. Omitted/empty callbacks attempt closure;
tabs that block it keep the success page. Always re-check status on return.

The hosted flow offers Gmail, including Google-hosted custom domains, personal
Outlook, and iCloud Mail, then verifies actual Venmo receipts.
`VenmoGmailConnectError` is separate from `CashError`; no emails, mailbox
tokens or app-specific passwords reach the partner. Configure `venmoGmail: { appearance, popup }`
for branding and desktop dimensions; omission keeps Peer defaults.
See the README for error codes, native callbacks, package-free URLs, and
customization, plus `examples/venmo-link.ts`.

## Gates (when contributing to this repo)

- The `Required` CI check must be green to merge; a failed or cancelled CI
  job blocks the merge. Trust CI, not a local checkout, for repo state.
- The pre-commit hook (installed by `bun install`) formats and lints staged
  files with zero warnings, then runs an incremental `tsc --noEmit` when
  TypeScript is staged, or typechecks the staged snapshot when a module is
  deleted or renamed. Do not bypass it with `--no-verify`.
- Prefer lint and type checks; add unit tests for real logic, not assertions
  that a mock was called or returned its canned value.

## Payment lifecycle

Code under these paths decides what can happen to a payment:

- `src/engine/**`
- `src/client/**`
- `src/react/**`
- `src/codecs/**`

Its lifecycle is specified in Peer's payment lifecycle spec, which the team maintains,
and the `payment-lifecycle` check compares every pull request with that spec. Before changing a
status, a guard, who may act, where funds move, an emitted event or webhook, or a timeout there,
read the entity's machine in the spec and change the spec in the same piece of work. Then put
`Payment-Spec: <reference to the spec change>` in the pull request description, or
`Payment-Spec: no-change (<reason>)` when the lifecycle is the same. A changed status enum,
contract event or function, or webhook event also needs `.github/payment-lifecycle/manifest.json`
refreshed in the same pull request.
