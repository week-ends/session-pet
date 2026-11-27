CREATE TABLE IF NOT EXISTS saves (
  author_id TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('post', 'skin')),
  target TEXT NOT NULL,
  created_at TEXT NOT NULL,
  PRIMARY KEY (author_id, kind, target)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS saves_recent ON saves (author_id, kind, created_at);

CREATE TABLE IF NOT EXISTS board_communities (
  tag TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  emoji TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  sort INTEGER NOT NULL DEFAULT 0,
  state TEXT NOT NULL DEFAULT 'visible' CHECK (state IN ('visible', 'hidden')),
  created_at TEXT NOT NULL
) WITHOUT ROWID;

CREATE TABLE IF NOT EXISTS subscriptions (
  author_id TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('tag', 'character')),
  target TEXT NOT NULL,
  created_at TEXT NOT NULL,
  PRIMARY KEY (author_id, kind, target)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS subscriptions_target ON subscriptions (kind, target);

CREATE INDEX IF NOT EXISTS board_likes_author ON board_likes (author_id, created_at);
CREATE INDEX IF NOT EXISTS board_likes_post_time ON board_likes (post_id, created_at);
CREATE INDEX IF NOT EXISTS skin_likes_skin_time ON skin_likes (skin_id, created_at);
CREATE INDEX IF NOT EXISTS skin_installs_day ON skin_installs (skin_id, day);

INSERT OR IGNORE INTO board_communities (tag, name, emoji, description, sort, state, created_at) VALUES
  ('기능제안', '기능제안', '💡', '펫에 바라는 기능을 적어 주세요', 1, 'visible', '2026-11-21T00:00:00Z'),
  ('버그', '버그', '🐞', '이상하게 움직이면 알려 주세요', 2, 'visible', '2026-11-21T00:00:00Z'),
  ('스킨', '스킨', '🎨', '만든 스킨과 만들고 싶은 스킨 이야기', 3, 'visible', '2026-11-21T00:00:00Z'),
  ('질문', '질문', '❓', '쓰는 법이 궁금할 때', 4, 'visible', '2026-11-21T00:00:00Z');
