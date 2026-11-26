#!/usr/bin/env node
// Generates docs/settings.md from app/src/main/settings.ts, so the documented
// schema can never drift from the Settings type. Runs in CI (node app/scripts/
// settings-doc.mjs && git diff --exit-code docs/settings.md) and in the flake's
// checks (the generator is a plain Node script with zero npm dependencies —
// a nix derivation can run it without pnpm install).
//
// The parser is deliberately regex-based rather than a full TS AST walk: the
// Settings type is hand-written in a fixed `/** comment */ key?: type` shape,
// and a regex keeps the script dependency-free (typescript is a huge closure;
// the flake check would balloon for no benefit). If settings.ts ever moves
// away from that shape, this script's regexes must move with it.

import { readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..')
const srcPath = join(root, 'app/src/main/settings.ts')
const outPath = join(root, 'docs/settings.md')
const source = readFileSync(srcPath, 'utf8')

// ---- 1. locate the Settings type body -----------------------------------------
const decl = 'export type Settings = {'
const typeStart = source.indexOf(decl)
if (typeStart < 0) throw new Error(`${srcPath}: no Settings type`)
// the type contains inline object types (Array<{...}>), so the first `}` is
// not the end of the declaration — the closing brace is the one at the start
// of its own line
const typeEnd = source.indexOf('\n}', typeStart)
if (typeEnd < 0) throw new Error(`${srcPath}: unterminated Settings type`)
// a comment may precede the declaration covering its first members
// ("theme: light or dark …; language: the interface's …") — keep it in play
const typeBody = source.slice(Math.max(0, source.lastIndexOf('/**', typeStart)), typeEnd)

// ---- 2. one entry per `/** comment */ key?: type` ------------------------------
// the type is hand-written with one doc comment per member. Comments sit on
// their own line ahead of the member or inline after a previous member; the
// first members (theme, language) share a comment that precedes the whole
// declaration, so they are documented explicitly. A small line-oriented
// state machine is more robust here than regex gymnastics: comment lines
// accumulate into a buffer, member declarations flush it.
const prefixDocs = {
  theme: 'light or dark regardless of the system; follows the system when left out',
  language: "the interface's language; the computer's when left out",
  myName: "what the person is called in their meetings; their Mac's full name when left out",
}

const declOnly = typeBody.slice(typeBody.indexOf('{') + 1)
const members = []
let doc = ''
for (const raw of declOnly.split('\n')) {
  const comment = raw.match(/^\s*\/\*\*([\s\S]*?)\*\//)
  if (comment) {
    doc = comment[1].replace(/\s+/g, ' ').trim()
    // inline member after an inline comment, e.g. `... */ myName?: string`
    const inline = raw.match(/\*\/\s*(?<key>\w+)\?\s*:\s*(?<type>.+?)\s*$/)
    if (inline) {
      if (!(inline.groups.key in prefixDocs)) members.push({ key: inline.groups.key, doc, type: inline.groups.type.replace(/[\s,]+$/, '') })
      doc = ''
    }
    continue
  }
  const member = raw.match(/^\s*(?<key>\w+)\?\s*:\s*(?<type>.+?)\s*$/) // one member per line
  if (member && !(member.groups.key in prefixDocs)) {
    members.push({ key: member.groups.key, doc, type: member.groups.type.replace(/[\s,]+$/, '') })
    doc = ''
  }
  // continuation lines of a multi-line type (calendarLinks' Array<{...}>) have no key
}
for (const [key, d] of Object.entries(prefixDocs)) {
  const tm = declOnly.match(new RegExp(`${key}\\?:\\s*([^;\n]+)`))
  if (!tm) throw new Error(`${srcPath}: no type for prefix key ${key}`)
  const docMatch = d
  members.unshift({ key, doc: docMatch, type: tm[1].replace(/[\s,]+$/, '').trim() })
}

// ---- 3. sanity: every member mentioned in the doc must be found ---------------
const expected = [
  'theme', 'language', 'myName', 'welcomed', 'calendarLinks', 'introSeen', 'notesUpgradeSkipped',
  'setupDismissed', 'openAtLogin', 'showInMenuBar', 'showNextMeeting', 'showRecordingPill',
  'showInDock', 'notificationsAsked', 'notificationsAskedFor', 'axAsked', 'aiApps', 'aiAppChanges',
  'stopWhenCallEnds', 'recordingReminder', 'includeRecordingCredit', 'keepRecordings', 'recordingsOffAt',
  'mic', 'hiddenCalendarIds', 'hideEventsWithoutCallLink', 'jargon', 'spoken', 'summaryLanguage',
  'autoUpdate', 'lastUpdateCheck',
]

// defaults are *behavior*, expressed in accessor functions and comment
// phrasing rather than in the type — so they are recorded here, checked for
// coverage against the extracted keys
const defaults = {
  theme: 'follow the system',
  language: "the computer's locale",
  myName: "the Mac's full name",
  welcomed: 'not asked yet',
  calendarLinks: 'none',
  introSeen: 'not seen',
  notesUpgradeSkipped: 'not skipped',
  setupDismissed: 'not dismissed',
  openAtLogin: 'off',
  showInMenuBar: 'on',
  showNextMeeting: 'on',
  showRecordingPill: 'on',
  showInDock: 'on',
  notificationsAsked: 'ignored',
  notificationsAskedFor: 'none',
  axAsked: 'not asked',
  aiApps: 'off',
  aiAppChanges: 'off',
  stopWhenCallEnds: 'on',
  recordingReminder: 'on',
  includeRecordingCredit: 'on',
  keepRecordings: 'on',
  recordingsOffAt: 'unset',
  mic: 'Auto',
  hiddenCalendarIds: 'none',
  hideEventsWithoutCallLink: 'off',
  jargon: 'none',
  spoken: 'English only',
  summaryLanguage: "the meeting's language",
  autoUpdate: 'on',
  lastUpdateCheck: 'unset',
}

const found = new Set(members.map((m) => m.key))
const missing = expected.filter((k) => !found.has(k))
if (missing.length) throw new Error(`${srcPath}: expected keys not found: ${missing.join(', ')}`)
// every key found in the type must also be covered by the script's knowledge
const unknown = [...found].filter((k) => !(k in defaults))
if (unknown.length) throw new Error(`settings-doc.mjs: new keys need a default and a group: ${unknown.join(', ')}`)

// ---- 4. semantically group the keys (kept in sync with app behavior) -----------
// machine-manageable vs session state: the same split the home-manager module
// (nix/hm-module.nix) and docs rely on.
const manageable = new Set([
  'theme', 'language', 'myName', 'openAtLogin', 'showInMenuBar', 'showNextMeeting', 'showRecordingPill',
  'showInDock', 'stopWhenCallEnds', 'recordingReminder', 'includeRecordingCredit', 'keepRecordings',
  'mic', 'hiddenCalendarIds', 'hideEventsWithoutCallLink', 'jargon', 'spoken', 'summaryLanguage',
  'autoUpdate',
])

// ---- 5. render ---------------------------------------------------------------
const link = (key) => `https://github.com/FrigadeHQ/yogurt/blob/main/app/src/main/settings.ts#${key}`
const md = (type) =>
  type
    .replace(/Array<([^>]+)>/g, 'array of $1')
    .replace(/import\('([^']*)'\)\.(\w+)/g, '$2 (from $1)')
    .replace(/\s+/g, ' ')
    .trim()

const rows = members.map((m) => `| \`${m.key}\` | ${md(m.type)} | ${defaults[m.key] ?? '?'} | ${m.doc} |`)
const manageableRows = members.filter((m) => manageable.has(m.key)).map((m) => `\`${m.key}\``)
const sessionRows = members.filter((m) => !manageable.has(m.key)).map((m) => `\`${m.key}\``)

const generated = `# Yogurt settings.json

<!-- Generated by app/scripts/settings-doc.mjs from app/src/main/settings.ts — edit the source, not this file. -->

Yogurt keeps its settings in \`settings.json\` inside its data folder:

| Computer | Path |
| --- | --- |
| Mac | \`~/Library/Application Support/Yogurt/settings.json\` |
| Windows | \`%APPDATA%/Yogurt/settings.json\` |
| Linux | \`~/.config/Yogurt/settings.json\` (or \`$XDG_CONFIG_HOME/Yogurt/settings.json\` if set) |

The whole data folder (including the settings file) moves when \`YOGURT_USER_DATA\` is set before the app starts; \`docs/building.md\` uses this to keep development data separate.

## Semantics

The file is a **sparse JSON object**: every key is optional, and a missing key means the app's built-in default. Most boolean defaults follow the pattern *"on unless set to \`false\`"* — that is, the key must be present **and** \`false\` to turn the behavior off; absence is not the same as \`false\`. Session state (first-run flags, calendar links, opt-out timestamps) lives in the same file and is written by the app at runtime.

Writes are atomic: the app writes \`settings.json.tmp\` and renames it over \`settings.json\`, so a crash mid-save never leaves a half-written file. Reads tolerate a missing or corrupt file by treating it as \`{}\`.

External tools (configuration managers, backups) should **merge, not replace**: read the file, spread new keys over it, write back — the app's own \`updateSettings\` does exactly that (a shallow merge where \`undefined\` removes a key). Overwriting the file wholesale destroys session state like \`calendarLinks\`, which is sealed with the system keychain and cannot be reconstructed.

## Keys

| Key | Type | Default when missing | Meaning |
| --- | --- | --- | --- |
${rows.join('\n')}

## For configuration managers

Machine-manageable keys (safe to declare): ${manageableRows.join(', ')}.

Session state (do not manage externally): ${sessionRows.join(', ')}.

The authoritative source for this list is the \`Settings\` type in [app/src/main/settings.ts](${link('Settings')}), where each key is documented with a comment.
`

writeFileSync(outPath, generated)
console.log(`${outPath}: ${members.length} keys`)
