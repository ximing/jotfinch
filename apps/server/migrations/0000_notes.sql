CREATE TABLE "sync_state" ("id" integer PRIMARY KEY CHECK ("id" = 1), "cursor" bigint NOT NULL);
--> statement-breakpoint
INSERT INTO "sync_state" ("id", "cursor") VALUES (1, 0);
--> statement-breakpoint
CREATE TABLE "notes" (
  "id" uuid PRIMARY KEY,
  "cursor" bigint NOT NULL UNIQUE,
  "note" jsonb NOT NULL
);
--> statement-breakpoint
CREATE TABLE "receipts" (
  "id" uuid PRIMARY KEY,
  "digest" text NOT NULL,
  "body" bytea NOT NULL
);
