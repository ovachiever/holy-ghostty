# Holy Ghostty and agent-sessions Interoperability

Holy Ghostty owns its conversation archive and production crash resolver.
Library browsing, search, and restore do not require the `agent-sessions`
executable. Holy reads the `agent-sessions` index once, read-only, to import
the history that index retained; after that import neither product needs the
other's database.

## Provider Boundary

`HolyArchiveProviderRegistry` reads Claude Code, Codex, Antigravity, Droid,
Cursor, OpenCode, and Shoggoth history directly. It normalizes sessions,
messages, parent-child relationships, provider IDs, and project paths into Holy's archive database.
The source history remains owned by each provider.

Library displays command-style labels such as `agent-sessions list` and
`agent-sessions search`. These labels describe the view; they do not execute
an external indexer.

## Retained History Import

Providers delete or move transcripts. `agent-sessions` indexed many of them
first, so its index holds conversation text whose provider files no longer
exist. Provider discovery cannot recover those conversations. The import can.

`HolyArchiveAgentSessionsImporter` imports
`~/.cache/agent-sessions/sessions.db` into `holy-archive.sqlite3` through the
Library's own repository and indexer. It runs when Library prepares, after the
native incremental pass, so a session whose transcript is still on disk is
indexed from that transcript and never imported as a copy. A machine without
the index skips the step. So does a test host: under tests Library imports
only an index the test names, never the operator's.

### Reading the predecessor

The index is opened with `SQLITE_OPEN_READONLY` and `query_only`, never
read-write. Holy takes one consistent copy with SQLite's online backup, which
includes every transaction committed to the write-ahead log, and reads only
that copy afterwards. The copy is the pin: its SHA-256, byte size, schema
version, and per-table row counts are recorded with the import. It lives in
`AgentSessionsImport/` beside the Archive database, is kept across an
interruption, and is removed when a run finishes.

A WAL database is read through its `-shm` index, which SQLite builds beside the
log when it is missing; the database file and the log are not written. An index
with no `-wal` file has no log content and is read as immutable; that copy is
discarded if the file changed while it was taken. A log that cannot be indexed
stops the import. Holy does not read around committed transactions and does
not open the predecessor read-write to recover them.

### Table disposition

Every table of schema version 4 (`index/database.py`) has a disposition. A
table or column outside this list is reported by name and keeps the import
from completing; a newer schema version imports nothing.

| Predecessor table | Class | Disposition |
| --- | --- | --- |
| `sessions` | Durable history | Imported into `archive_sessions` when Holy holds no session with that id; reconciled against Holy's own session otherwise. |
| `messages` | Durable history | Imported into `archive_messages` in stored order with role, exact text, and time. Keyword search follows from Holy's own FTS triggers. The `has_code` and `tool_mentions` columns are flags the predecessor derived from the text; Holy derives its own from the stored text and does not copy them. |
| `summaries` | Durable, model output | Imported into `archive_summaries` with the recorded model and time, onto sessions that have no title. Holy's own title is never replaced. |
| `annotations` | Durable user data | Imported into `archive_annotations` with the recorded time and source. |
| `chats`, `chat_messages` | Durable user data | Imported into `archive_research_chats` and `archive_research_messages`. A chat continued in Holy keeps every row it gained. |
| `semantic_searches` | Durable user history | Imported into `archive_search_history`. |
| `chunks` | Derived text, paid vectors | Chunk text is rebuilt by `HolyArchiveChunker`. A stored embedding is kept only where the rebuilt chunk text is byte-identical to the predecessor's. |
| `messages_fts`, `sessions_fts` and their shadow tables | Derived | Rebuilt by Holy's FTS triggers. |
| `project_stats` | Derived | Rebuilt by `replaceProjectStats`. |
| `index_meta` | Predecessor bookkeeping | Not imported: reindex throttle stamps and the annotation sync time. |
| `schema_meta` | Predecessor bookkeeping | Not imported: the schema version is recorded in the pin. |

The predecessor keeps two more things outside its database. Annotation files
under `~/.local/share/agent-sessions/annotations/` are the source its
`annotations` table is synced from; the import reads the table. `metadata.json`
is a parse cache and carries nothing the tables lack.

### Sessions

A predecessor session Holy does not hold is first offered to its provider. If
the provider can still read that conversation from its own store, the provider
indexes it, and the session is Holy's own and resumable. Otherwise it becomes a
retained session. A retained session keeps its id, harness, project, times,
child type, and parent link. Its messages are stored under the Archive's
message namespace in the predecessor's order.
Chunks, tags, and previews are derived by the same code that derives them for a
parsed transcript. Its `extra` records the origin
(`holy.archive.origin = agent-sessions-index`), the pin, and whether its
recorded transcript path existed at import. No model is asked for anything.

A session both stores hold stays Holy's, and none of its rows is rewritten.
Each predecessor message then has to be proven held. It is held where its
exact bytes occur inside a message of Holy's with the same role and the same
time, reading both stores in order: equal to that message, or inside a longer
one. Bytes that already hold one message cannot hold the next. The time
matches when the predecessor stored none, when Holy's time truncates to the
predecessor's whole second, or when both name the same millisecond.

Nothing else counts. A matching provider id, a matching position, text that
differs only in whitespace, a shorter rendition, and a rewritten path are all
differences, and a transcript that still exists proves only what a provider
can parse today. Every message that is not proven held is stored byte for
byte, with its role and time, in a retained-text session beside the
conversation: `<session id>~agent-sessions-text`, a child of the conversation
in the same project. Its `extra` names the conversation and records where
each stored message sat in the predecessor's order. No provider names a
session that way, so native indexing rewrites the conversation whenever its
transcript changes and never touches the stored text.

A predecessor row with empty text is imported for a retained session and
counted, not stored, for a session Holy indexed itself: it holds nothing.

### Progress, interruption, completion

Sessions are imported one at a time through the indexer's staged atomic
publish, in batches bounded by `HolyArchiveWriteBudget` and paced by
`HolyArchiveWritePacer`. The import stores its phase, the last committed
predecessor rowid, and its write counts in `archive_index_meta`. A quit or a
cancelled task leaves that record and the pin; the next run continues from the
cursor. Every phase checks before it writes, so replaying a batch writes
nothing twice.

After the last phase a read-only pass reconciles the entire pin against the
Archive. Every session and every stored message row is assigned exactly one
verdict, and the totals must equal the pin's row counts. Retained sessions and
retained-text sessions are compared row for row; a SHA-256 over all of them is
computed from the pin and again from the Archive, and the two must match. A
message of a conversation Holy indexed itself has to be proven held again, or
found stored. The import is recorded complete only when this pass names no
unreconciled row.

| Outcome | Meaning | Next run |
| --- | --- | --- |
| complete | Every predecessor row is reconciled. | Returns the recorded result without reading or writing either store. |
| incomplete | Named rows could not be reconciled: malformed text, an unsupported value, an identifier owned by another harness or chat, an unclassified table or column, or predecessor text that is neither held nor stored. | Runs again when the predecessor's files change or the importer changes. A row a fresh run could still write is retried on the next run regardless. |
| paused | The run was interrupted. | Resumes from the stored cursor. |
| failed | The run could not start or proceed. | Runs again. |

A session with one unreadable message is not imported in part. Text holding a
NUL byte, a role or annotation type the Archive does not store, an unknown
harness, and an unreadable time are each reported with the row's identity.

Differences that lose nothing are listed as discrepancies and do not block
completion: predecessor messages stored beside a conversation, messages held
inside longer ones, a title or parent link Holy derived differently, and an
annotation the predecessor stored without a time.

The result is in `archive_index_meta` under
`agent_sessions_import.v2.receipt`, and Library's status line reports it. A
full reindex takes a fresh pin and reconciles every row again; it writes only
what the Archive does not already hold.

The import proves coverage at the moment it completes. Indexing a transcript
that changes afterwards follows the provider, as it always has. A full reindex
runs the import again and stores whatever Holy's own messages no longer hold.

### Reading, search, and resume

A retained session is listed, searched, read, tagged, and noted like any other.
Native incremental and full indexing never delete it: they act on transcripts
providers still have. The startup backlog check does not count retained
sessions as indexed provider files.

A retained session is not resumable, and nothing presents it as resumable. Its
stored resume command is empty and its recorded transcript path is evidence of
where the conversation once lived, never of a file that can be resumed. `HolyArchiveResumeLaunchSpec` builds no launch
for it, `HolyArchiveRestoreResolver` never returns it as a restore candidate,
and the Ask tools return `resume_command: null` with
`resume_unavailable_reason` and `archive_origin`. The detail pane states the
reason in place of a command.

A retained-text session is listed under its conversation as `retained text`.
A search hit in it surfaces the conversation. Ask's `get_session` returns its
id as `retained_text_session_id`, and `get_messages` reads it. It is text, not
a conversation: its reason says so and names the conversation to resume.

Semantic search covers a retained session only through embeddings the
predecessor had already stored for identical chunk text. Other chunks have no
vector until `generate missing embeddings` runs; keyword search covers all of
them from the start.

## Rehearsal, Rollout, and Rollback

Rehearse on consistent copies before a live import. Take both copies with
SQLite's backup, which includes committed WAL content:

```bash
sqlite3 "file:$HOME/.cache/agent-sessions/sessions.db?mode=ro" ".backup '<copies>/sessions.db'"
sqlite3 "file:$HOME/Library/Application Support/org.holyghostty.app/HolyGhostty/holy-archive.sqlite3?mode=ro" \
  ".backup '<copies>/holy-archive.sqlite3'"
```

`HolyArchiveLegacyImportRehearsalTests` drives the production importer,
indexer, repository, search, and Ask tools against those copies: an
interrupted run, the run that resumes it, a repeated run, a forced re-check,
and retrieval of named sessions. It is skipped unless
`HOLY_ARCHIVE_IMPORT_REHEARSAL` names a configuration file, and it refuses a
configuration that points at the operator's own stores. xcodebuild forwards
`TEST_RUNNER_HOLY_ARCHIVE_IMPORT_REHEARSAL` to the test host. The rehearsal
runs for minutes; run it with `xcodebuild test` directly, since the quiet
runner stops on the first change of the frontmost application.

The live import is the installed build opening Library. Before it:

1. Quit Holy, or leave Library closed, and back up `holy-archive.sqlite3` with
   the command above.
2. Record the predecessor's size, modification time, and SHA-256.

Rollback is restoring that backup of `holy-archive.sqlite3` while Holy is not
running, with its `-wal` and `-shm` files removed. The import adds no table and
does not change the schema version, so an older build opens the imported
database. That build does not know a retained session from an indexed one and
its Ask tools would print a provider resume command for it, so roll the
database back together with the build. The predecessor is not part of
rollback: it was never written.

## Restore Contract

`HolyWorkspaceStore` supplies `HolyArchiveRestoreResolver` to the restore engine.
The resolver implements the single and batch resolution protocols in process.
Single resolution is lookup-only. Batch resolution refreshes stale provider and
project scopes before looking up candidates.

Captured conversation identity takes precedence over time-based matching.
Fallback queries carry a working directory, harness, and activity timestamp in
Unix seconds. Results distinguish exact, ambiguous, absent, and unavailable.
`HolyRestoreAssignment` assigns candidates uniquely across the restore group.
An unavailable resolver keeps the row retryable. Sessions retained from
`agent-sessions` are excluded from candidates.

The resume command builder selects provider-specific arguments from the runtime
and conversation ID. Claude Code, Codex, Antigravity, and OpenCode v2 support
roster resume. Droid and Cursor remain archive providers without a Holy launch runtime.

`HolyRestoreResolveClient.swift` retains external CLI data types and a process
client for compatibility. The production workspace injects the native resolver.

## Database Ownership

Holy owns `holy-ghostty.sqlite3` for workspace state and `holy-archive.sqlite3`
for provider history, search, annotations, and research chats. Both live in
Holy's application-support container. The standalone `agent-sessions` index
remains separate and is never written by Holy. `agent-sessions` does not read
Holy's databases.

## Remote Archives

Federation reads the existing Holy archive on configured SSH hosts through
Python 3 and SQLite in read-only mode. It preserves the source host and provider
ID, caches bounded pages, and exposes stale results and host failures.
It does not execute the standalone `agent-sessions` CLI or reindex remote
provider history. A retained session on a remote host arrives with no resume
command, as it is stored.

Remote resume builds a Holy launch specification for the source host's SSH
destination and tmux socket. Remote annotations are edited on that host.

See the [guide](README.md#library) for user controls and the
[engineering spec](engineering-spec.md#library) for storage and search details.
