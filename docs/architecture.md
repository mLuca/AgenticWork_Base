# System Architecture

> **Living Document:** This file describes the **current truth** of the system as implemented. Update it whenever structural boundaries, data flows, key dependencies, or invariants change. Historical *reasons* behind decisions belong in `docs/adr/`.

---

## 1. System Overview

`<Replace with a concise description of what this system does, who uses it, and its runtime environment.>`

---

## 2. Components & Boundaries

| Component / Directory | Responsibility | Owned Interfaces |
| :--- | :--- | :--- |
| `<e.g., src/core/>` | `<Domain logic, pure functions>` | `<Internal types & APIs>` |
| `<e.g., src/api/>` | `<HTTP/CLI entrypoints>` | `<External endpoints / CLI flags>` |
| `<e.g., tests/>` | `<Unit & integration test suites>` | `<Test fixtures>` |

---

## 3. Data Flow

`<Add a brief sequence or Mermaid diagram showing how requests/events move through components and where state lives.>`

```mermaid
flowchart LR
    Input["Input / Trigger"] --> Core["Core Domain"]
    Core --> Storage["Persistence / Output"]
```

---

## 4. Tech Stack & Key Dependencies

* **Language / Runtime:** `<e.g., Python 3.12 / Node 22 / Rust 1.85>`
* **Key Libraries:** `<List major frameworks/libraries and why each is used>`
* **Data Stores / External Services:** `<Databases, queues, APIs>`

---

## 5. Core Invariants

Rules that **must never be broken** by any change (enforced during Reviewer Stage 2):

1. `<Example: Domain layer has zero imports from HTTP/UI/transport layers.>`
2. `<Example: All external input is validated at the boundary before entering core logic.>`
3. `<Example: Every behavioral change has a corresponding automated test.>`

---

## 6. Verification Strategy

* **Fast deterministic gate:** `just check` (formatting, linting, type-checking, unit tests, `taskmd validate`)
* **Integration / E2E tests:** `<Command or notes if run separately>`
