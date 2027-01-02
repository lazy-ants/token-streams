# token-streams

[![CI](https://github.com/lazy-ants/token-streams/actions/workflows/ci.yml/badge.svg)](https://github.com/lazy-ants/token-streams/actions/workflows/ci.yml) [![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

Linear token streams in about 200 lines of Solidity: vesting schedules and payroll that unlock every
second. Built and tested with [Foundry](https://book.getfoundry.sh/), no external dependencies.

```
deposit ──┐            unlocked(t) = deposit · (t − start) / (end − start)
          │      ╱─────  (0 before start, full after end)
          │    ╱
          │  ╱
          └─╱──────────── time
          start     end
```

## How it works

| Function | Who | What |
|---|---|---|
| `create(recipient, token, deposit, start, end)` | anyone | Locks `deposit` tokens, returns a stream id. |
| `createWithDuration(recipient, token, deposit, duration)` | anyone | The same for a stream that begins now and lasts `duration` seconds. |
| `withdrawable(id)` / `streamedAmount(id)` | view | Unlocked-and-unclaimed / unlocked-in-total. |
| `withdraw(id, amount)` | recipient | Pulls part of the unlocked balance. |
| `cancel(id)` | sender or recipient | Pays the recipient what is unlocked, refunds the rest to the sender. |

`create` rejects a `start` in the past, measured when the transaction is included in a block. "Now" on
your side is already the past by then, so use `createWithDuration` for a stream that begins right away.

## Safety properties

- **Conservation of funds**: for every stream, `paid to recipient + refund to sender == deposit`;
  fuzz-tested together with monotonicity (`unlocked(t)` never decreases and never exceeds `deposit`).
- **Checks-effects-interactions plus a reentrancy lock** on every state-changing function; a token
  that calls back during `transfer` is covered by a test.
- **Fee-on-transfer tokens are rejected** (received amount must equal the deposit); rebasing tokens
  are unsupported.
- **A blocked recipient cannot hold the refund**: tokens such as USDC can block an address. If the
  token refuses the recipient's payment during `cancel`, the sender is still refunded, and the
  recipient's part stops growing and stays withdrawable (`PayoutDeferred`).
- **Recipients that could never withdraw are rejected**: the streams contract itself and the token.
- Tokens that return nothing (USDT), return `false` or answer with malformed data are handled and tested.
- Streams are deleted once fully paid out, or cancelled with both payments made.
- Rounding goes in favour of the sender: integer division can only delay, never over-pay.

## Develop

```bash
forge install foundry-rs/forge-std --no-git
forge test -vvv
```

CI compares gas use with `.gas-snapshot`. After a change that affects it, update the file
with the Foundry version named in [ci.yml](.github/workflows/ci.yml), because versions count gas
differently:

```bash
forge snapshot --no-match-test '^(testFuzz|invariant)'
```

> Not audited. Ideas for extensions: cliff periods, transferable stream NFTs, native-ETH streams.

## License

MIT © Lazy Ants
