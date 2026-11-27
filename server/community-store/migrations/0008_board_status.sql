ALTER TABLE board_posts ADD COLUMN status TEXT CHECK (status IS NULL OR status IN ('done'));
ALTER TABLE board_replies ADD COLUMN official INTEGER NOT NULL DEFAULT 0 CHECK (official IN (0, 1));
