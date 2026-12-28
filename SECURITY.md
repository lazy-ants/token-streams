# Security policy

This code is **not audited**. Do not deposit funds you cannot afford to lose.

## Reporting a vulnerability

Please do not open a public issue for security problems. Use GitHub's private vulnerability
reporting: **Security → Report a vulnerability** on this repository. Include a description,
the affected function, and a proof of concept (a Foundry test is ideal).

## Scope and known limitations

- Fee-on-transfer tokens are rejected at stream creation.
- Rebasing and ERC-777 style tokens are unsupported.
- If a token blocks the sender's address, `cancel` reverts, because the refund cannot be delivered. The
  recipient can still withdraw as the stream unlocks.
- Rounding favours the sender by at most one unit per withdrawal window.
