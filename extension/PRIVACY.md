# IUT for eClass: privacy policy

IUT for eClass is an unofficial extension for students of Inha University in Tashkent. It is not made or endorsed by the university.

## What it sends, and where

The extension has no server of its own. It sends nothing to its developer or to anyone else: no analytics, no crash reports, no tracking.

It connects only to the university's own services, as the student who uses it, over HTTPS:

| Service | What the extension does there |
|---|---|
| `eclass.inha.ac.kr` | Signs in with the student's eClass login and reads their courses, deadlines, attendance, marks and notifications |
| `ins.inha.uz` | Signs in with the student's INS login and reads their grades |
| `mail.inha.uz` | Signs in with the student's university mail login, reads their mail, and sends or saves the messages they write |
| `iut.edupage.org` | Reads the public timetable, with no login |

So the data that leaves the browser is the student's own: their logins, sent only to the service each one belongs to, and the mail they write, sent to the university's mail server. Firefox lists these as "authentication information" and "personal communications" when the extension is installed.

### Ask AI, only if the student turns it on

Ask AI is an optional, experimental assistant. It does nothing until the student reads its notice in Settings and saves their own Anthropic API key; only then does the extension ask the browser for access to `api.anthropic.com` (and, on Firefox, for sending "website content").

With it set up, each question the student asks goes to Anthropic (`api.anthropic.com`) under the student's own key, together with a short summary (the date and time, the next class, how many things are due, which courses are at their absence limit, and, if allowed, the GPA and the unread mail count) and whatever the assistant looks up with the tools the student allowed: the timetable, deadlines, attendance and exams; grades and marks; mail, searched and read. The student chooses these in Settings: Auto allows all of them, Custom only the ones ticked. Nothing about the student's name, student ID or logins is sent. Anthropic's terms for API customers apply to what it receives, and its usage is billed to the student's key. Nothing goes to the developer.

The assistant can propose a mail or mark a deadline done, but only the student's Confirm does it, and a proposed mail only opens in the extension's Mail for the student to send. Chats are kept only while the page is open.

## What it keeps, and where

- **Logins.** A login is saved only when the student saves it, in Settings or by ticking "Remember" on eClass's sign-in page. The password is encrypted with AES-GCM under a key that can't be read back out, kept in the extension's own storage in this browser. It is never synced to other devices.
- **What it has read.** Courses, marks, deadlines, attendance, the timetable and recent mail are kept in the extension's storage in this browser, so the views open at once and work offline.
- **Settings.** Theme, class group, absence limits, notification switches, and Ask AI's permissions and model.
- **Ask AI's key,** if the student saves one: encrypted like a password, read only by the extension's background worker, sent only to Anthropic. Remove key in Settings deletes it.

Signing out of a service in Settings removes its saved login and the data read from it. Removing the extension removes everything it kept.

## Pages it changes

On `eclass.inha.ac.kr` the extension restyles the page and adds its own parts. Those parts, and the views that show mail and passwords, are kept out of reach of eClass's own scripts: the views run in the extension's own page, in a frame eClass can't read into.

## Contact

Questions and problems: https://github.com/kamol1dn/inha_app/issues

The source code is public: https://github.com/kamol1dn/inha_app
