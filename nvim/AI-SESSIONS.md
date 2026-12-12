# Find the conversation behind a line

Open a tracked file and press **Space g h**. The newest change appears first.
Green additions and red deletions show what Git traced. A filled circle marks
a commit with a session reference. Press **Enter** on a change to read the
prompt, response summary, and rationale saved in that commit. Press **q** to
close each panel.

To browse code first, run `:AITrace`. Move through the read-only copy using
normal motions or search. **Enter** returns to the source and opens the
selected line’s history. **q** leaves without tracing.

Git traces committed changes. A new or edited line may have no history yet.
Git can group nearby edits together. A turn describes the commit as a whole.
Without a turn number the viewer shows the full linked record. Without a
record it can only show the code changes.

## Record a session in any Git project

1. From a project file, run `:AISession fix-search` before editing code. Pick a
   public topic. The date and topic form the filename in the Git root’s
   `.ai-sessions/` directory. Use `:AISession` alone to reopen a record.
2. Fill in the template. Quote the prompt after removing private details.
   Summarize the reply, decisions, mistakes and tests. Run `:AITurn` in the
   session editor for each new exchange. Keep the summary current.
3. Review and use `:write`. If the editor finds possible private data it
   replaces it in memory and stops. Check the changes and write again.
4. Stage the reviewed file with your code using Git or `:lazygit`. From Neovim
   run `:AILink 2` for turn 2, or `:AILink` for the entire conversation.
   Select the record. This checks the staged copy and sets register **a**.
5. In the Git message editor, leave a blank line after the message and paste
   with `"ap`. Keep the session reference last. Commit both files together.

```text
Fix search in nested folders

AI-Turn: 2
AI-Session: .ai-sessions/2026-12-12-fix-search.md
```

## Privacy boundaries

No agent chat is collected automatically. An agent can maintain the Markdown
directly using the project instructions. Only the session editor's normal
write and the link command check content. Direct filesystem writes and Git
commits can bypass these checks. Review the staged diff before committing.

The local filter looks for common credentials, home paths, emails, and some
phone numbers. It can miss names, unusual secrets and sensitive context, or
mask harmless text. Set `vim.g.ai_session_redact` to a list of additional
literal strings in a private local configuration. Keep sensitive values out of
tracked configuration, filenames and commit messages. The session editor
disables swap and undo. Clipboard tools and other plugins may retain text.

Requires Git, Python 3.8+ and Neovim 0.11+. To run the temporary project test
from this configuration directory, use
`nvim --headless -u NONE -i NONE -l scripts/test_sessions.lua`.
