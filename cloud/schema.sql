CREATE TABLE IF NOT EXISTS calendars (
  name TEXT PRIMARY KEY,
  display_name TEXT NOT NULL,
  revision INTEGER NOT NULL DEFAULT 1,
  color TEXT,
  position TEXT
) WITHOUT ROWID;

INSERT OR IGNORE INTO calendars (name, display_name, position) VALUES
  ('todo', 'To Do', '1'),
  ('groceries', 'Groceries', '2');

CREATE TABLE IF NOT EXISTS reminders (
  calendar TEXT NOT NULL REFERENCES calendars(name),
  id TEXT NOT NULL,
  data TEXT NOT NULL,
  PRIMARY KEY (calendar, id)
) WITHOUT ROWID;

CREATE TRIGGER IF NOT EXISTS reminder_created AFTER INSERT ON reminders BEGIN
  UPDATE calendars SET revision = revision + 1 WHERE name = new.calendar;
END;

CREATE TRIGGER IF NOT EXISTS reminder_edited AFTER UPDATE ON reminders WHEN old.data <> new.data BEGIN
  UPDATE calendars SET revision = revision + 1 WHERE name = new.calendar;
END;

CREATE TRIGGER IF NOT EXISTS reminder_removed AFTER DELETE ON reminders BEGIN
  UPDATE calendars SET revision = revision + 1 WHERE name = old.calendar;
END;
