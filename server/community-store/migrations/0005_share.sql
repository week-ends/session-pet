CREATE TABLE IF NOT EXISTS share_views (
  kind TEXT NOT NULL CHECK (kind IN ('skin', 'pack')),
  target TEXT NOT NULL,
  day TEXT NOT NULL,
  step TEXT NOT NULL CHECK (step IN ('view', 'bot', 'open')),
  n INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (kind, target, day, step)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS share_views_day ON share_views (day);

CREATE TABLE IF NOT EXISTS skin_installs (
  skin_id TEXT NOT NULL,
  installer TEXT NOT NULL,
  day TEXT NOT NULL,
  PRIMARY KEY (skin_id, installer)
) WITHOUT ROWID;
