# Record code changes

Each commit that changes code in this project comes with a short change record at
`.ai-sessions/YYYY-MM-DD-short-topic.md`, relative to the Git repository root. It
is a note for future readers, like a detailed commit message. It is not a log of
the chat. Write it once the change is done, just before committing. If a later
commit continues the same topic, add a new numbered section to the same file.

Write for someone new to the project. Use short sentences and explain technical
terms. Treat the record as public. Replace keys, tokens, passwords, personal
details and home-directory paths with `[redacted]`. That includes the quoted
request.

Use this template. Add one numbered section per commit.

```markdown
# <topic>

Date: YYYY-MM-DD · Agent: <harness and model>

## Summary
<Two to four plain sentences: what was requested, what changed, anything left to do.>

## Changes

### 1. <short title of the change>

**Asked:**
> <the request this change answers, with required redactions>

**Did:** <What changed in the code, and which tests were run or skipped.>

**Why:** <Why this approach fits the code, and any trade-off a reader should know about.>

**Code:** `path/to/file.lua`, `function_name`
```

Use file and function names instead of line numbers. Where a decision might
puzzle a reader, add a one-line code comment pointing to the record and section
number. Commit the record with the changes it describes. End the commit message
with the actual record path in this form:

```text
AI-Session: .ai-sessions/YYYY-MM-DD-short-topic.md
```

When a commit matches one numbered section, put `AI-Turn: <number>` immediately
above the final `AI-Session` line. See [the Neovim workflow](AI-SESSIONS.md).

## Version every commit

Read [the repository versioning guide](../CONTRIBUTING.md) before committing.
Keep a change and its record together. Check the latest tag and create an
annotated version tag for each commit.
