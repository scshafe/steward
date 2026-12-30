# Steward

Steward is a self-hosted personal chief of staff. One conversation follows the
owner between phone and computer. The owner describes a goal, can see who is
working on it, and returns to the same conversation for decisions and results.

## Current priority: develop Steward through Steward

Deliver the [one-session development milestone](development-session.md) before
additional polish, personal orchestration or iOS. Preserve the identity, history,
Pi branch, project and constraints of the selected conversation across client
updates. Rehearse with invented data first; no live handoff is authorized.

Build a [native Mac conversation window](../apps/macos/README.md).
Chat, structured Terminal and adjustable Split are projections of one session.
The Mac must stay open through connectivity loss; drafts, reading position and
missed events must survive reconnect without replaying uncertain requests.
Keep models and persistent agents on the server. Start with a fictional,
in-memory prototype, then rehearse persistence and reconnect before integrating.
See the [milestones](roadmap.md) and [session ownership model](mac-sessions.md).

## Longer-term acceptance: one complete delegation

In a fictional project, ask Steward to fix a failing test. A
project brain assigns an implementer and an independent reviewer. The owner
can keep chatting, disconnect, and return on another device to see the result,
the review and the test evidence. A declined change stays declined.

Prove that the task survives a server restart and context compaction. A
duplicate client submission must not dispatch twice. If execution was interrupted
after a possible side effect, reconcile the outcome before continuing. A quota
stop must preserve work without silently changing models or incurring charges.

## Design commitments

- **Conversation:** Keep the transcript, decisions, tasks and permissions
  independent of Pi, the first runtime. Compact the working context; preserve
  the searchable history, subject to owner deletion. Make handoffs explicit.
- **Initiative:** Pursue established goals, surface useful connections and
  propose new work. Separate a suggestion from an approved assignment.
- **Memory:** Keep dated, sourced facts and inferences distinct. Support local
  search, a knowledge graph, background consolidation, conflict detection and
  owner correction or deletion, including derived entries.
- **Delegation:** Give each project a persistent brain and scoped memory.
  Allow temporary teams, parallel independent tasks, role-specific models,
  independent review and controlled requests between projects.
- **Resources:** Enforce permissions and spending limits outside the model.
  Reserve capacity for conversation, defer low-priority work, measure outcomes
  and recommend changes. Use conservative estimates when quotas are uncertain.
- **iOS:** Start with conversation, task progress and decisions. Add voice,
  rich messages, project chats, knowledge and resource views, sharing, widgets,
  Live Activities and configurable notifications in stages.

## Publication boundary

Standard MIT for original software and documentation. Use fictional examples
and fixtures. Keep credentials, private conversations, memories, real task
history and deployment configuration outside the repository. Preserve
third-party licenses and attribution.
