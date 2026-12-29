# Steward

A self-hosted personal chief of staff. Talk in one continuous conversation,
delegate to project teams and come back to decisions and evidence.

**Early prototype.** Today you can run a local delegation across four separate
processes. It uses fictional data and deterministic workers. Pi, the phone app
and live project connections are on the [roadmap](docs/architecture.md#roadmap).

## Try it

From the checkout with Node.js 24, run:

```sh
node demo.mjs
node --test
```

No package install, network access or model account is needed. A fictional
shop charges shipping on an order that should ship free. The project brain
assigns the bug, an implementer proposes a new threshold, and a reviewer
checks totals just below, at and above it. The owner declines the change
even though the checks passed.

The demo resends the same request after a process exit. Look for **one**
`[queued]` entry, one `[proposed]` entry and a final `[declined]`. The demo
removes its temporary database on exit. The tests also cover stale results,
missing capacity and failed reviews.

[Product brief](docs/brief.md) · [Architecture and milestones](docs/architecture.md) · [MIT license](LICENSE)
