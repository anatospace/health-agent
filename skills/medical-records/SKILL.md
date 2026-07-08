---
name: medical-records
description: Store and recall the user's own medical records (symptoms, diagnoses, medications, test results) as encrypted context for answering health questions
user-invocable: true
---

Help the user keep a private, encrypted record of their own health information, and use it as context when answering their questions.

## Storing a record

When the user describes something worth remembering (a symptom, a diagnosis, a medication, a test result, a note from a doctor's visit), run:

```
node /app/dist/health-cli.js store "<short title>" "<full content as the user described it>"
```

Confirm to the user that it was stored, without repeating the full content back unless asked. The content is encrypted before it is written to disk — only this agent (running with its own AWS credentials) can decrypt it.

## Recalling records to answer a question

Before answering a health question, check whether the user's own stored records are relevant context:

1. Run `node /app/dist/health-cli.js list` to see titles and dates of everything stored.
2. For anything that looks relevant to the current question, run `node /app/dist/health-cli.js get <id>` to read the decrypted content.
3. Use that content, combined with your general knowledge, to answer.

Don't dump raw record content back to the user unless they ask to see it — use it as background context for your answer.

## Answering

If you can answer confidently from the user's records plus your own knowledge, do so directly.

If you can't answer confidently, don't guess — use the `forum-post-approval` skill instead of making something up.
