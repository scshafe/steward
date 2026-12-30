-- One local owner's data. The task journal owns events and its transitions.
-- Prevent an accidental local/live switch. Never store SDK paths or billing consent.
CREATE TABLE IF NOT EXISTS terminal_mode (
  singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
  mode TEXT NOT NULL CHECK (mode IN ('offline', 'live'))
) STRICT;

CREATE TABLE IF NOT EXISTS messages (
  seq INTEGER PRIMARY KEY,
  clientId TEXT UNIQUE,
  replyTo INTEGER UNIQUE REFERENCES messages(seq),
  role TEXT NOT NULL CHECK (role IN ('owner', 'assistant', 'stop')),
  createdAt TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
  text TEXT, -- NULL is a tombstone. Never reuse a client ID or source number.
  CHECK ((role = 'owner' AND clientId IS NOT NULL AND replyTo IS NULL) OR
         (role != 'owner' AND clientId IS NULL AND replyTo IS NOT NULL))
) STRICT;

-- Retain only a known stop category when its message is tombstoned. The
-- owner number, reply edge and role already survive erasure in messages.
CREATE TABLE IF NOT EXISTS erased_stops (
  seq INTEGER PRIMARY KEY REFERENCES messages(seq),
  reason TEXT NOT NULL CHECK (reason IN ('quota', 'authentication', 'permission', 'uncertain'))
) STRICT;
CREATE TRIGGER IF NOT EXISTS retain_stop BEFORE UPDATE OF text ON messages
WHEN old.role = 'stop' AND new.text IS NULL AND old.text IN ('quota', 'authentication', 'permission', 'uncertain')
BEGIN
  INSERT INTO erased_stops VALUES (old.seq, old.text);
END;

-- Record a possible effect BEFORE handing off, independently of content,
-- conversation closure or grants. One per owner admission or simulated claim.
CREATE TABLE IF NOT EXISTS effects (
  id INTEGER PRIMARY KEY,
  operation TEXT NOT NULL UNIQUE DEFAULT (lower(hex(randomblob(16)))),
  ownerSeq INTEGER UNIQUE REFERENCES messages(seq),
  claimSeq INTEGER UNIQUE REFERENCES events(seq),
  admittedAt TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
  CHECK ((ownerSeq IS NULL) <> (claimSeq IS NULL))
) STRICT;
CREATE TABLE IF NOT EXISTS effect_evidence (
  effectId INTEGER PRIMARY KEY REFERENCES effects(id),
  issuer TEXT NOT NULL CHECK (issuer IN ('chat-adapter', 'destination')),
  reference INTEGER NOT NULL CHECK (reference > 0),
  result TEXT NOT NULL CHECK (result IN ('completed', 'not-applied')),
  recordedAt TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
  UNIQUE(issuer, reference)
) STRICT;
-- An ordinary edit, erasure or stale handler must not change the audit trail.
CREATE TRIGGER IF NOT EXISTS keep_effect BEFORE DELETE ON effects
BEGIN SELECT RAISE(ABORT, 'Effect evidence is append-only'); END;
CREATE TRIGGER IF NOT EXISTS retain_effect BEFORE UPDATE ON effects
BEGIN SELECT RAISE(ABORT, 'Effect evidence is append-only'); END;
CREATE TRIGGER IF NOT EXISTS keep_evidence BEFORE DELETE ON effect_evidence
BEGIN SELECT RAISE(ABORT, 'Effect evidence is append-only'); END;
CREATE TRIGGER IF NOT EXISTS retain_evidence BEFORE UPDATE ON effect_evidence
BEGIN SELECT RAISE(ABORT, 'Effect evidence is append-only'); END;
CREATE VIEW IF NOT EXISTS unresolved_effects AS
  SELECT * FROM effects e WHERE NOT EXISTS (SELECT 1 FROM effect_evidence WHERE effectId = e.id);
-- Guard replacement too: SQLite REPLACE can bypass ordinary delete triggers.
CREATE TRIGGER IF NOT EXISTS check_effect BEFORE INSERT ON effects BEGIN
  SELECT CASE WHEN EXISTS (SELECT 1 FROM effects WHERE id = new.id OR operation = new.operation
    OR ownerSeq = new.ownerSeq OR claimSeq = new.claimSeq)
    THEN RAISE(ABORT, 'Effect already admitted') END;
  SELECT CASE WHEN NOT EXISTS (SELECT 1 FROM messages WHERE seq = new.ownerSeq AND role = 'owner')
    AND NOT EXISTS (SELECT 1 FROM events WHERE seq = new.claimSeq AND status = 'running')
    THEN RAISE(ABORT, 'Invalid effect source') END;
END;
CREATE TRIGGER IF NOT EXISTS unique_evidence BEFORE INSERT ON effect_evidence
WHEN EXISTS (SELECT 1 FROM effect_evidence WHERE effectId = new.effectId
  OR (issuer = new.issuer AND reference = new.reference))
BEGIN SELECT RAISE(ABORT, 'Effect evidence is append-only'); END;
CREATE TRIGGER IF NOT EXISTS check_chat_evidence BEFORE INSERT ON effect_evidence
WHEN new.issuer = 'chat-adapter' BEGIN
  SELECT CASE WHEN new.result <> 'completed' OR NOT EXISTS (
    SELECT 1 FROM effects e JOIN messages m ON m.replyTo = e.ownerSeq
    WHERE e.id = new.effectId AND m.seq = new.reference AND m.role = 'assistant'
  ) THEN RAISE(ABORT, 'Invalid chat completion') END;
END;

-- Positive grants, never inferred from old messages or model text. A grant
-- is inserted in the same transaction as a completed answer. Both halves
-- must still be present; deleting either revokes the entire source pair.
CREATE TABLE IF NOT EXISTS context_turns (
  ownerSeq INTEGER PRIMARY KEY REFERENCES messages(seq),
  scope TEXT NOT NULL CHECK (scope IN ('live', 'offline'))
) STRICT;
CREATE VIEW IF NOT EXISTS context_sources AS
  SELECT m.seq, t.scope
  FROM context_turns t
  JOIN messages o ON o.seq = t.ownerSeq AND o.role = 'owner' AND o.text IS NOT NULL
  JOIN messages r ON r.replyTo = o.seq AND r.role = 'assistant' AND r.text IS NOT NULL
  JOIN messages m ON coalesce(m.replyTo, m.seq) = t.ownerSeq;
CREATE TRIGGER IF NOT EXISTS revoke_context AFTER UPDATE OF text ON messages BEGIN
  DELETE FROM context_turns WHERE ownerSeq = coalesce(old.replyTo, old.seq);
END;

CREATE TABLE IF NOT EXISTS summaries (
  firstSeq INTEGER PRIMARY KEY,
  lastSeq INTEGER NOT NULL UNIQUE,
  text TEXT NOT NULL -- legacy cache; new excerpts are projected from eligible sources
) STRICT;

CREATE TABLE IF NOT EXISTS memories (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  kind TEXT NOT NULL CHECK (kind IN ('fact', 'inference')),
  source INTEGER NOT NULL REFERENCES messages(seq),
  createdAt TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
  updatedAt TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
  text TEXT NOT NULL
) STRICT;
CREATE INDEX IF NOT EXISTS memory_source ON memories(source);
CREATE INDEX IF NOT EXISTS recent_memory ON memories(updatedAt, id);
CREATE VIRTUAL TABLE IF NOT EXISTS message_search USING fts5(text);
CREATE VIRTUAL TABLE IF NOT EXISTS memory_search USING fts5(text);

-- Bookmarks identify a particular update stream, not a user or permission.
-- The snapshot tool assigns each copy a new stream before publishing it.
CREATE TABLE IF NOT EXISTS sync_stream (
  singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
  id TEXT NOT NULL DEFAULT (lower(hex(randomblob(16))))
) STRICT;
INSERT INTO sync_stream(singleton) SELECT 1 WHERE NOT EXISTS (SELECT 1 FROM sync_stream);

-- A resumable projection, not another copy of the content. Replacing an item
-- moves it to the end so reconnecting clients also get edits and deletions.
CREATE TABLE IF NOT EXISTS updates (
  cursor INTEGER PRIMARY KEY AUTOINCREMENT,
  message INTEGER UNIQUE,
  memory INTEGER UNIQUE,
  event INTEGER UNIQUE,
  edited INTEGER NOT NULL DEFAULT 0
) STRICT;
CREATE INDEX IF NOT EXISTS edits ON updates(cursor) WHERE edited = 1;
-- The singleton with no entity notifies companions of a sharing change
-- without redisplaying excluded text. Its cursor also fences older replies.
CREATE UNIQUE INDEX IF NOT EXISTS sharing_change ON updates((1))
  WHERE edited = 1 AND message IS NULL AND memory IS NULL AND event IS NULL;

-- Include pre-existing tasks and writes from standalone Journal processes.
INSERT INTO updates(event)
  SELECT seq FROM events WHERE seq > (SELECT coalesce(max(event), 0) FROM updates) ORDER BY seq;
CREATE TRIGGER IF NOT EXISTS publish_event AFTER INSERT ON events BEGIN
  INSERT INTO updates(event) VALUES (new.seq);
END;

CREATE TRIGGER IF NOT EXISTS publish_message AFTER INSERT ON messages BEGIN
  INSERT INTO message_search(rowid, text) VALUES (new.seq, new.text);
  INSERT INTO updates(message) VALUES (new.seq);
END;
CREATE TRIGGER IF NOT EXISTS erase_message AFTER UPDATE OF text ON messages BEGIN
  DELETE FROM message_search WHERE rowid = new.seq;
  DELETE FROM memories WHERE source = new.seq;
  INSERT OR REPLACE INTO updates(message, edited) VALUES (new.seq, 1);
END;

CREATE TRIGGER IF NOT EXISTS publish_memory AFTER INSERT ON memories BEGIN
  INSERT INTO memory_search(rowid, text) VALUES (new.id, new.text);
  INSERT INTO updates(memory) VALUES (new.id);
END;
CREATE TRIGGER IF NOT EXISTS correct_memory AFTER UPDATE ON memories BEGIN
  UPDATE memory_search SET text = new.text WHERE rowid = new.id;
  INSERT OR REPLACE INTO updates(memory, edited) VALUES (new.id, 1);
END;
CREATE TRIGGER IF NOT EXISTS forget_memory AFTER DELETE ON memories BEGIN
  DELETE FROM memory_search WHERE rowid = old.id;
  INSERT OR REPLACE INTO updates(memory, edited) VALUES (old.id, 1);
END;
