# BR: AP Statistics Homework Platform

Student homework site for AP Statistics (sections 1A, 2A, 2B, 3B), built like the H. Math 1 platform.

- `index.html` – student site (pick class → tap name → 4-digit PIN)
- `teacher.html` – gradebook, question insights, schedule, roster & PINs, Canvas export, preview as student
- `corrections.html` – test corrections: students tap what they missed, get feedback, then pass a reassessment (70%, or 2 of 3) for 15 points back
- `img/` – graphs used in the questions
- `supabase/corrections_schema.sql` – database setup for test corrections (run once in Supabase → SQL Editor)
- `supabase/42_skills.sql` – “Skills to practice” card on the student homepage (skill list, test → skill maps, study hub links; no student data). Student results load from a private file that is never committed.
- `supabase/41_test_mode_updates.sql` – Test mode: Room + Separate setting unlock codes, “same score for everyone with this answer”, and Test mode teacher by teacher with “Give a copy” (run once; the dashboard hides these until it's run)
- `supabase/tm_followthrough.sql` – Test mode follow-through grading: a numeric answer can also be checked against the student's own earlier line (run once; other tests score the same as before)
- `.github/workflows/corrections-email.yml` + `scripts/corrections-email.mjs` – daily 4 PM email listing who finished their corrections

Answers are checked on the Supabase server (`aps_` functions). Answer keys and PINs are **not** stored in this repo.
Test-correction answer keys and reassessment content are loaded per test from a private content file, not stored here.
