---
name: log-attempt
description: Record a failed attempt, dead end or abandoned approach in docs/ATTEMPTS.md, as the exercise brief asks ("if you get stuck, document what you tried and why"). Use whenever a command, deployment or design approach fails and is not immediately fixed.
---

# Log an attempt

The brief says: *"If you get stuck, document what you tried and why. That
information is valuable to us."* Reviewers use it to judge debugging
approach, so record failures honestly and specifically.

## Steps

1. Ask Ahmed (or take from the session) the facts; do not invent any.
2. Append an entry to `docs/ATTEMPTS.md` (create it with the heading
   `# Attempts, dead ends and how they were resolved` if missing):

   ```markdown
   ## YYYY-MM-DD – <short title>

   - **Goal:** what I was trying to do
   - **What happened:** exact error (trimmed log excerpt in a code block)
   - **What I tried:** each attempt and its result, in order
   - **Root cause:** if found; otherwise "unknown" plus the current hypothesis
   - **Outcome:** fixed (link to commit) / worked around (how) / left open (why)
   - **What I would do with more time:**
   ```
3. If the outcome changes a documented decision, update the README
   (Known limitations or the Security trade-offs table) in the same commit.
4. Link `docs/ATTEMPTS.md` from the README "Known limitations" section the
   first time an entry is added.
