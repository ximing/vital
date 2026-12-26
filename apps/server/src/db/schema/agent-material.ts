import { char, pgTable, primaryKey, text, timestamp, varchar } from 'drizzle-orm/pg-core';

/**
 * Last model input we already sent for a background job.
 * A repeat of the same fingerprint skips the call, including after a failure.
 */
export const agentMaterialFingerprints = pgTable(
  'agent_material_fingerprints',
  {
    userId: char('user_id', { length: 36 }).notNull(),
    kind: varchar('kind', { length: 32 }).notNull(),
    /** Outcome id for a per-thread headline. Empty for user-level jobs. */
    subject: varchar('subject', { length: 36 }).notNull().default(''),
    fingerprint: text('fingerprint').notNull(),
    updatedAt: timestamp('updated_at', { withTimezone: true, mode: 'date' }).notNull(),
  },
  (t) => [primaryKey({ columns: [t.userId, t.kind, t.subject] })],
);
