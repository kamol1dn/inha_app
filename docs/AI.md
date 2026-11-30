# Ask AI (experimental)

An optional assistant in the app and in the extension. The student brings their own Anthropic API key; the
app routes each question to Claude Haiku, Sonnet or Opus by how hard it looks, lets the model look things up
through tools, and shows native widgets in its answers. Off until the student turns it on.

The app and the extension share one contract, so both behave the same:

| File | What it is |
|---|---|
| `assets/ai/system.md` | The system prompt, sent as is |
| `assets/ai/tools.json` | Every tool, its permission scope, and which widget kinds need which scope |
| `assets/ai/routing.json` | The routing keywords and the model, effort and label of each tier |
| `test/fixtures/ai_route_cases.json` | Questions and the tier each must route to; both test suites run them |

Change behaviour there, not in code, and both clients follow.

## Privacy

This is the one feature that sends data somewhere other than IUT's own services, and only when the student
sets it up: their question, the `<app_context>` summary, and whatever the tools they allowed return go to
`api.anthropic.com` under their own key, and Anthropic's terms for API customers apply. Nothing goes to us.
The key is kept like a login (Android's encrypted storage; the extension's vault). Chats are kept in memory
only and are gone when the screen or page closes. Name, student ID and logins are never sent.

Before the first question the student sees a one-time notice and must tap **I understand**:

> Ask AI is experimental. Your questions, and the parts of your data you allow below, are sent to Anthropic
> using your API key, and Anthropic's API usage is billed to that key. Answers can be wrong: check anything
> important in the app itself. You are responsible for what you ask, what you allow it to read, and what you
> do with its answers.

## Permissions

**Auto** allows every scope. **Custom** shows one checkbox per scope:

| Scope | Tools | In `<app_context>` |
|---|---|---|
| `study`: Schedule, deadlines, attendance, exams | `get_schedule`, `get_deadlines`, `get_attendance`, `get_exams`, `search_timetable`, widgets `deadlines`, `attendance`, `schedule` | Next class; counts of open deadlines in the next 3 days and overdue; courses at or over their absence limit |
| `grades`: Grades and scores | `get_grades`, `get_course_scores` | GPA |
| `mail`: Mail (search and read) | `search_mail`, `read_mail` | Unread count |
| `actions`: Actions, after you confirm | `draft_mail`, `mark_deadline_done` | — |

A tool whose scope is off is not sent at all, and `show_widget`'s `kind` enum is cut to the kinds whose scope
(`widgetKinds` in `tools.json`, `null` = always) is on. A tool call for a missing scope (an old turn) gets
`is_error` "not allowed in Ask AI settings". Defaults: Custom with `study` only.

Settings also has **Model**: Auto (routing below), or always Haiku, Sonnet or Opus; and **Remove key**.

## Routing

`route(question, prior)`, where `prior` is how many questions the student already asked in this chat:

1. `q` = the question lowercased and trimmed; `score` = 0.
2. +1 if `q` is longer than 160 characters, +1 more if longer than 400.
3. +2 for each `deep` stem `q` contains, counting at most 2 stems.
4. +1 if `q` contains any `write` stem.
5. +1 if stems from 2 or more `topics` groups occur.
6. +1 if `prior` ≥ 6.
7. `fast` when `score` is 0, `balanced` up to 2, `deep` from 3.

Stems are plain substrings. Under each answer the app shows the tier's label ("Haiku") and, unless it was
`deep`, **Think harder**: it asks the same question again one tier up, as a new turn ("Think harder about
that."), with the earlier answer still in the history.

## Providers

Everything above this line (permissions, routing, context, tools, widgets, the loop) is provider-neutral.
Only an `AiProvider` knows a vendor's wire format. Adding one (OpenAI, Gemini, a local model) means one new
provider class per client and one entry under `providers` in `routing.json`; nothing else changes.

The neutral shapes, the same names in Dart and TypeScript:

- `AiMessage { role: user | assistant, blocks: AiBlock[] }`
- `AiBlock`, one of:
  - `AiText { text }`
  - `AiToolCall { id, name, input }`
  - `AiToolResult { callId, content (string), isError }`
  - `AiOpaque { provider, raw }`: anything else the provider returned (Anthropic's thinking and fallback
    blocks). Sent back unchanged to the provider that made it, dropped for any other, never shown.
- `AiTool { name, description, schema }`: a `tools.json` entry without `scope`.
- `AiRequest { tier: { model, options }, system, tools, messages }`; `options` is the tier's provider-specific
  bag from `routing.json`, which only the provider reads.
- `AiReply { blocks, stop: end | toolCalls | maxTokens | refused, model }`
- `AiError { kind: auth | rateLimit | server | network | badRequest, message }`, which the UI words.
- `AiProvider { id, label, keyPrefix, keyUrl, send(AiRequest, apiKey) -> AiReply }`

Settings store the provider id (only `anthropic` today, so no picker is shown) and one key per provider.

## The Anthropic request

`POST https://api.anthropic.com/v1/messages`, headers `anthropic-version: 2026-10-21`,
`content-type: application/json`, the key, and `anthropic-beta: server-side-fallback-2026-07-01` on tiers
whose `fallbacks` is true. Dart has no official SDK, so the app posts the JSON with Dio and sends the key as
`x-api-key`. The extension calls through `@anthropic-ai/sdk` 1.8.0 (`client.beta.messages.create`, with
`dangerouslyAllowBrowser`, which adds `anthropic-dangerous-direct-browser-access`), which sends the key as
`Authorization: Bearer`; the API accepts either. The SDK runs only in the extension's worker, which holds
the key: the page sends each request through the `aiSend` RPC.

```json
{
  "model": "<tier model>",
  "max_tokens": 16000,
  "system": "<assets/ai/system.md>",
  "tools": [<allowed tools, without the "scope" key>],
  "output_config": { "effort": "<tier effort>" },
  "cache_control": { "type": "ephemeral" },
  "fallbacks": "default",
  "messages": [...]
}
```

`effort` and `fallbacks` come from the tier's `options`; `fallbacks` only when true. No `thinking` (adaptive by default on all three models; Opus 5.5
rejects disabling it), no `temperature`, no `tool_choice` (forced choice is a 400 on Sonnet and Opus 5.5).
The system prompt and tool list stay byte-identical for a given set of scopes, so the prefix caches.

Each student turn is one user message whose content is two text blocks: first
`<app_context>…</app_context>` (built fresh), then the question. The context is plain lines:

```
Now: Tue 3 Dec 2026, 10:42 (Asia/Tashkent)
Allowed: study, grades
Next class: Data Structures, lecture, B-204, 11:00–12:30 (today)
Due in the next 3 days: 2 open, 1 overdue
Absence limit reached: Physics 1 (4 of 4)
GPA: 3.81 of 4.5
```

Lines for scopes that are off are left out; a line whose data isn't loaded says "not loaded yet".

## The loop

1. Send. Append the reply's **whole** content (for Anthropic: thinking, fallback and tool_use blocks included,
   unchanged) as the assistant message. Switching models between turns is fine: the API drops, unbilled,
   blocks a model can't read.
2. `stop_reason`:
   - `end` (`end_turn`): done.
   - `toolCalls` (`tool_use`): run every `tool_use` block of the message (reads in parallel; actions one at a time, in
     order, each waiting for the student), then send all `tool_result`s in **one** user message, and loop.
   - `maxTokens`: show what came, with "The answer was cut off."
   - `refused` (`refusal`): show "The model declined to answer this one." and keep the chat usable.
3. At most 8 requests per question; after that show "Stopped after too many steps." A tool that throws
   returns `is_error: true` with a short message; it never ends the loop.

The answer renders the assistant messages' `text` blocks (Markdown: paragraphs, bullets, bold, inline code)
and widgets in content order. While it works, one line names the step: "Reading deadlines…",
"Searching mail…". Errors from the API (401 bad key, 429, 5xx, offline) show as a line with **Retry**; a 401
says "Anthropic refused the API key" and links to Ask AI settings.

## Tools

Results are compact JSON (`tool_result` content is the JSON text). Every read result has `as_of` (when its
source was last fetched, ISO 8601, or null) and leaves out internal fields. Times are local ISO 8601 without
offset (`2026-12-03T11:00`).

- `get_schedule`: `{as_of, classes: [{date, course, kind, room, teacher, start, end}]}`; `to` before `from` or
  a span over 14 days is an error. Exam and class-free days give `{date, note: "exam period, no classes"}`.
- `get_deadlines`: `{as_of, deadlines: [{id, title, course, kind, opens, due, status}]}`, soonest first,
  class periods left out. `id` is `reminderStem` (the key dismissals use); `title` is tidied as on the
  Deadlines rows. Statuses: `open`, `overdue`, `submitted`, `watched`, `marked done`. Without `include_done`,
  an item is listed when it is `open`, or when its time is less than 2 days ago or still ahead; its time is
  when it was submitted for `submitted` (the due time when eClass gives none) and the due time otherwise. So
  an overdue item drops off 2 days after it was due, a submitted one 2 days after it was handed in.
- `get_attendance`: `{as_of, courses: [{course, absences, lates, limit, left, status, vods_watched, vods_total}]}`.
- `get_exams`: `{period, exams: [{course, date, start, end, room, note?}], not_in_exam_timetable?}` or
  `{no_exams: true}`. `period` reads "Midterm, Fall 2026". `room` is the one the student set, else "one of
  B209, B210", else null. `note` appears when the sheet lists several sittings nothing tells apart;
  `not_in_exam_timetable` names the student's courses the sheet has no exam for.
- `search_timetable`: one day of the **whole university's** timetable from EduPage (every class group, room
  and teacher), for questions about rooms, teachers and other groups. Filters `room`, `teacher`, `group`,
  `course` match part of the text ignoring case and spaces; `at` (HH:MM) keeps classes running then; at least
  one is needed. `{as_of, date, note?, classes: [{course, groups, room, teacher, start, end}], truncated?}`,
  in time order, at most 60. It is the same EduPage download as the student's own timetable, parsed for every
  group (`campusLessons`); each client keeps it in memory for 6 hours (the app in `AppData`, the extension in
  its worker) and never in the cache. `note` warns that an exam-period day may not follow it.
- `get_grades`: `{as_of, gpa, gpa_scale: 4.5, credits, terms: [{term, term_gpa, courses: [{course, credits,
  grade}]}]}`, newest term first; `grade` is "not graded yet" for a course without a letter.
- `get_course_scores`: `{as_of, course, total, out_of, note?, categories: [{name, weight, items: [{title,
  score, max, weight}]}]}`. `total` is the accumulated weighted score out of `out_of` (usually 100), as on the
  Scores screen, or eClass's own percentage when it can't be worked out; the item's `weight` is its % of its
  category; `score` is null while unmarked. `note` says when the grades page is closed (marks without
  weights) or eClass shows none. A course that matches nothing is an error listing the course names.
- `search_mail`: `{messages: [{id, from, to, subject, received, unread, attachments, preview}]}`, preview
  ≤ 200 characters.
- `read_mail`: `{id, from, to, cc, subject, received, attachments: [name], body, truncated}`.

### Actions

The loop pauses on an action and the answer shows a card with the proposal and **Confirm** / **Cancel**:

- `draft_mail`: To, Cc, Subject and the body. Confirm opens the compose screen with them filled in (a reply
  when `reply_to_id` resolves to a message), result `{"opened_in_compose": true}`. The student sends it there,
  or doesn't. The AI never sends mail.
- `mark_deadline_done`: "Mark *title* done?" Confirm calls the same code as the Deadlines screen, result
  `{"done": true}`.

Cancel returns `{"declined": true}`. Leaving the screen with a card open counts as Cancel.

### Widgets

`show_widget` returns `{"shown": true}` right away (or `is_error` for unknown ids or missing fields, so the
model can fix the call) and the answer draws the card where the call sits:

| Kind | Card |
|---|---|
| `deadlines` | The app's own deadline rows for those ids (tap opens the item, as on Deadlines) |
| `attendance` | An absence meter per matched course (absences against the limit, status colour) |
| `schedule` | That date's classes as schedule rows |
| `bar_chart` | Horizontal bars: label, value with unit, bar length against `max` (or the largest value) |
| `table` | Ruled table with `columns` as the header; extra cells dropped, missing ones blank |
| `checklist` | Lines with a tick or an empty box |

## Where it lives

- **App**: an **Ask AI** icon (sparkle) in Today's app bar, just left of Settings, opens the Ask AI screen.
  Its app bar has New chat and a settings button for the key, permissions and model. Settings has an
  "Ask AI (experimental)" row that opens the same.
- **Extension**: an **Ask AI** entry after Mail in the extension's sidebar and in the IUT menu inside
  eClass, route `#/ai`, and an Ask AI section in Settings. The key is sealed in the vault like a password
  (`vault.ai.v1`, one per provider); the snapshot only says which providers have one. The extension asks for
  `https://api.anthropic.com/*` as an optional host permission when the student saves a key (on Firefox,
  with the optional data collection `websiteContent`), so nobody who doesn't use it is asked.
- **Release**: the extension's workflow builds on changes to `assets/ai/**`, and the source archive it uploads
  for Mozilla's review includes `assets/ai`, which the extension bundles.
