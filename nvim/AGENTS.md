# Record code changes

For every session that changes code in this project, keep one Markdown record at
`.ai-sessions/YYYY-MM-DD-short-topic.md` relative to the Git repository root.
Create it before the first code change. Include earlier exchanges from the same
session. Update the summary and conversation after every exchange, even if work
is still in progress.

Write for someone new to the project. Use short sentences and explain technical
terms. Treat the record as public. Replace keys, tokens, passwords, personal
details and home-directory paths with `[redacted]` before writing anything,
including quotes. Preserve the rest of each user message verbatim.

Use this template. Repeat the numbered section for each exchange.

```markdown
# <session topic>

Date: YYYY-MM-DD · Agent: <harness and model>

## Summary
<Three to five plain sentences covering the request, work done and remaining work.>

## Conversation

### 1. <turn title>

**Asked:**
> <exact user message with required redactions>

**Did:** <Summarize replies, changes, tool results, tests and what went untested.>

**Why:** <Explain decisions, alternatives, mistakes, dead ends and reversals.>

**Code:** `path/to/file.lua`, `function_name`
```

Use file and function names instead of line numbers. Where a decision might
puzzle a reader, add a one-line code comment pointing to the record and turn
number. Commit the record with the changes it describes. End the commit message
with the actual record path in this form:

```text
AI-Session: .ai-sessions/YYYY-MM-DD-short-topic.md
```

When a commit belongs to one turn, put `AI-Turn: <number>` immediately above
the final `AI-Session` line. If several turns explain the commit, omit the turn
and let the reader see the whole conversation. See [the Neovim workflow](AI-SESSIONS.md).

## Version every commit

Read [the repository versioning guide](../CONTRIBUTING.md) before committing.
Keep a feature and its session record together. Check the latest tag and create
an annotated version tag for each commit.
