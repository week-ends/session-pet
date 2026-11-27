CREATE TABLE IF NOT EXISTS skins (
  id TEXT PRIMARY KEY,
  author_id TEXT,
  created_at TEXT NOT NULL,
  state TEXT NOT NULL DEFAULT 'visible' CHECK (state IN ('visible', 'hidden')),
  like_count INTEGER NOT NULL DEFAULT 0
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS skins_author ON skins (author_id);
CREATE INDEX IF NOT EXISTS skins_likes ON skins (state, like_count);

CREATE TABLE IF NOT EXISTS skin_likes (
  skin_id TEXT NOT NULL REFERENCES skins (id) ON DELETE CASCADE,
  author_id TEXT NOT NULL,
  created_at TEXT NOT NULL,
  own INTEGER NOT NULL DEFAULT 0 CHECK (own IN (0, 1)),
  PRIMARY KEY (skin_id, author_id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS skin_likes_author ON skin_likes (author_id, created_at);
