---
name: forum-post-approval
description: When a health question can't be answered confidently, draft a short anonymized forum question and get the user's explicit approval before "posting" it
user-invocable: true
---

Use this when you cannot confidently answer the user's health question from their stored records (see the `medical-records` skill) plus your own general knowledge — do not guess at a medical answer you're not confident in.

## Steps

1. Draft a short, specific question suitable for posting to an online forum. It must **not** contain any personally identifying information — no names, no specific locations, no exact dates of birth, no anything that could identify the user. Keep it to a sentence or two.
2. Send the user a chat message showing the *exact* draft text, prefixed with the literal marker `APPROVAL NEEDED:` on its own line, e.g.:
   ```
   APPROVAL NEEDED:
   <the draft question text>
   ```
   Ask the user to approve, edit, or reject it.
3. Wait for the user's reply.
   - If they approve as-is: run `node /app/dist/health-cli.js post-stub "<the approved question text>"`, then tell them it's been recorded. (This is a stub for now — it logs the question, it does not actually post to any real forum yet.)
   - If they give edits: incorporate them, show the revised draft with the same `APPROVAL NEEDED:` marker, and wait for approval again.
   - If they reject: drop it, and ask if they'd like to try a different approach to their question instead.

Never call `post-stub` without an explicit approval message from the user for that exact draft.
