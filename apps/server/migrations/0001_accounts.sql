CREATE TABLE accounts (
  id uuid PRIMARY KEY,
  issuer text NOT NULL,
  subject text NOT NULL,
  email text NOT NULL,
  name text NOT NULL,
  cursor bigint NOT NULL DEFAULT 0,
  UNIQUE (issuer, subject),
  UNIQUE (issuer, email)
);
--> statement-breakpoint
-- Never hand the v1 shared collection to the first person to log in.
INSERT INTO accounts (id, issuer, subject, email, name, cursor)
SELECT '00000000-0000-4000-8000-000000000000', 'legacy', 'local', '', '个人空间', cursor FROM sync_state WHERE id=1;
--> statement-breakpoint
ALTER TABLE notes ADD COLUMN owner uuid REFERENCES accounts(id);
--> statement-breakpoint
ALTER TABLE receipts ADD COLUMN owner uuid REFERENCES accounts(id);
--> statement-breakpoint
UPDATE notes SET owner='00000000-0000-4000-8000-000000000000';
--> statement-breakpoint
UPDATE receipts SET owner='00000000-0000-4000-8000-000000000000';
--> statement-breakpoint
ALTER TABLE notes ALTER COLUMN owner SET NOT NULL, DROP CONSTRAINT notes_pkey, DROP CONSTRAINT notes_cursor_key, ADD PRIMARY KEY (owner,id), ADD UNIQUE(owner,cursor);
--> statement-breakpoint
ALTER TABLE receipts ALTER COLUMN owner SET NOT NULL, DROP CONSTRAINT receipts_pkey, ADD PRIMARY KEY (owner,id);
--> statement-breakpoint
CREATE TABLE sessions (
  digest text PRIMARY KEY, owner uuid NOT NULL REFERENCES accounts(id), expires bigint NOT NULL
);
--> statement-breakpoint
CREATE INDEX sessions_expiry ON sessions(expires);
