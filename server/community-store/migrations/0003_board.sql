CREATE TABLE IF NOT EXISTS board_posts (
  id INTEGER PRIMARY KEY,
  author_id TEXT NOT NULL,
  author_name TEXT NOT NULL,
  ip_hash TEXT NOT NULL,
  body TEXT NOT NULL,
  created_at TEXT NOT NULL,
  state TEXT NOT NULL DEFAULT 'visible' CHECK (state IN ('visible', 'kept', 'reported', 'hidden')),
  like_count INTEGER NOT NULL DEFAULT 0,
  reply_count INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS board_posts_author ON board_posts (author_id, id);
CREATE INDEX IF NOT EXISTS board_posts_ip ON board_posts (ip_hash, id);

CREATE TABLE IF NOT EXISTS board_post_tags (
  tag TEXT NOT NULL,
  post_id INTEGER NOT NULL REFERENCES board_posts (id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  PRIMARY KEY (tag, post_id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS board_post_tags_post ON board_post_tags (post_id);

CREATE TABLE IF NOT EXISTS board_replies (
  id INTEGER PRIMARY KEY,
  post_id INTEGER NOT NULL REFERENCES board_posts (id) ON DELETE CASCADE,
  author_id TEXT NOT NULL,
  author_name TEXT NOT NULL,
  ip_hash TEXT NOT NULL,
  body TEXT NOT NULL,
  created_at TEXT NOT NULL,
  state TEXT NOT NULL DEFAULT 'visible' CHECK (state IN ('visible', 'kept', 'reported', 'hidden'))
);
CREATE INDEX IF NOT EXISTS board_replies_post ON board_replies (post_id, id);
CREATE INDEX IF NOT EXISTS board_replies_author ON board_replies (author_id, id);
CREATE INDEX IF NOT EXISTS board_replies_ip ON board_replies (ip_hash, id);

CREATE TABLE IF NOT EXISTS board_images (
  key TEXT PRIMARY KEY,
  post_id INTEGER NOT NULL REFERENCES board_posts (id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  content_type TEXT NOT NULL,
  size INTEGER NOT NULL,
  width INTEGER NOT NULL,
  height INTEGER NOT NULL,
  created_at TEXT NOT NULL
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS board_images_post ON board_images (post_id, position);

CREATE TABLE IF NOT EXISTS board_likes (
  post_id INTEGER NOT NULL REFERENCES board_posts (id) ON DELETE CASCADE,
  author_id TEXT NOT NULL,
  created_at TEXT NOT NULL,
  PRIMARY KEY (post_id, author_id)
) WITHOUT ROWID;

CREATE TABLE IF NOT EXISTS board_reports (
  kind TEXT NOT NULL CHECK (kind IN ('post', 'reply')),
  target_id INTEGER NOT NULL,
  reporter TEXT NOT NULL,
  ip_hash TEXT NOT NULL,
  created_at TEXT NOT NULL,
  PRIMARY KEY (kind, target_id, reporter)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS board_reports_reporter ON board_reports (reporter, created_at);
CREATE INDEX IF NOT EXISTS board_reports_ip ON board_reports (ip_hash, created_at);
CREATE UNIQUE INDEX IF NOT EXISTS board_reports_target_ip ON board_reports (kind, target_id, ip_hash);

CREATE TABLE IF NOT EXISTS board_attempts (
  ip_hash TEXT NOT NULL,
  action TEXT NOT NULL,
  day TEXT NOT NULL,
  n INTEGER NOT NULL,
  PRIMARY KEY (ip_hash, action)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS board_attempts_day ON board_attempts (day);
