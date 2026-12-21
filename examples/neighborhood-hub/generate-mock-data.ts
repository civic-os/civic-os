#!/usr/bin/env ts-node
/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU Affero General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU Affero General Public License for more details.
 *
 * You should have received a copy of the GNU Affero General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

/**
 * Mock data for the Neighborhood Engagement Hub tool library.
 *
 * Unlike the schema-driven generators of the other examples, this one knows the
 * NEH domain: a reservation only counts when it is a submitted guided form with
 * a tools step, tool lines and a workflow status, and the workflow's triggers
 * (overlap check, notifications, checkout creation) fire on UPDATE. Records are
 * therefore inserted already in their final state.
 *
 * It keeps everything the init scripts seed (logins, tool catalog, categories)
 * and touches only its own rows: users whose email ends in @mock-neh.example,
 * their borrower records and everything those borrowers own. Each run removes
 * the previous run's rows first, so it can be re-run.
 *
 * Usage (from the repository root, with the stack running):
 *   npm run generate neighborhood-hub            # insert into the database
 *   npm run generate neighborhood-hub -- --sql   # write mock_data.sql only
 * or without examples/neighborhood-hub/.env:
 *   POSTGRES_PASSWORD=... npx ts-node examples/neighborhood-hub/generate-mock-data.ts
 */

import { faker } from '@faker-js/faker';
import { Client } from 'pg';
import * as fs from 'fs';
import * as path from 'path';
import { fileURLToPath } from 'url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));

const MOCK_EMAIL_DOMAIN = 'mock-neh.example';
const TIME_ZONE = 'America/Detroit';

interface MockDataConfig {
  /** Faker seed, so runs on the same day produce the same data. */
  seed: number;
  /** Mock borrowers to create, on top of the seeded logins' borrower records. */
  borrowers: number;
  /** Reservations spread over the months before today, and a few ahead. */
  reservations: number;
  /** Reservations served this month, so the monthly cards clear suppression. */
  currentMonthReservations: number;
  /** How many months back the reservation history starts. */
  monthsOfHistory: number;
  trainingRecords: number;
  outputPath: string;
}

const DEFAULT_CONFIG: MockDataConfig = {
  seed: 301,
  borrowers: 20,
  reservations: 60,
  currentMonthReservations: 10,
  monthsOfHistory: 18,
  trainingRecords: 15,
  outputPath: './mock_data.sql',
};

interface ToolType {
  id: number;
  display_name: string;
  is_qty_managed: boolean;
  total_quantity: number | null;
}

interface MockBorrower {
  userId: string;
  firstName: string;
  lastName: string;
  status: 'approved' | 'pending' | 'rejected' | 'barred';
}

type WorkflowStatus =
  | 'pending'
  | 'approved'
  | 'checked_out'
  | 'returned'
  | 'completed'
  | 'denied'
  | 'cancelled';

/** SQL literal for a string, or NULL. */
function lit(value: string | null | undefined): string {
  if (value === null || value === undefined) return 'NULL';
  return `'${value.replace(/'/g, "''")}'`;
}

function isoDate(d: Date): string {
  return d.toISOString().slice(0, 10);
}

function addDays(d: Date, days: number): Date {
  const out = new Date(d);
  out.setUTCDate(out.getUTCDate() + days);
  return out;
}

function status(entityType: string, key: string): string {
  return `(SELECT id FROM metadata.statuses WHERE entity_type = ${lit(entityType)} AND status_key = ${lit(key)})`;
}

function category(entityType: string, key: string): string {
  return `(SELECT id FROM metadata.categories WHERE entity_type = ${lit(entityType)} AND category_key = ${lit(key)})`;
}

/** The borrower id of a mock user, by user id. */
function borrowerOf(userId: string): string {
  return `(SELECT id FROM public.borrowers WHERE user_id = ${lit(userId)})`;
}

/** Rows of mock borrowers, for the reset and the final updates. */
const MOCK_BORROWER_IDS = `SELECT b.id FROM public.borrowers b
  JOIN metadata.civic_os_users_private p ON p.id = b.user_id
  WHERE p.email LIKE '%@${MOCK_EMAIL_DOMAIN}'`;

class NehMockDataGenerator {
  private client: Client | null = null;
  private statements: string[] = [];
  private toolTypes: ToolType[] = [];
  private today: Date;
  private config: MockDataConfig;

  constructor(config: MockDataConfig) {
    this.config = config;
    faker.seed(config.seed);
    const now = new Date();
    this.today = new Date(Date.UTC(now.getFullYear(), now.getMonth(), now.getDate()));
  }

  async connect(): Promise<void> {
    this.client = new Client({
      host: process.env['POSTGRES_HOST'] || 'localhost',
      port: parseInt(process.env['POSTGRES_PORT'] || '15432', 10),
      database: process.env['POSTGRES_DB'] || 'civic_os_db',
      user: process.env['POSTGRES_USER'] || 'postgres',
      password: process.env['POSTGRES_PASSWORD'] || 'postgres',
    });
    await this.client.connect();
    console.log('Connected to database');
  }

  async disconnect(): Promise<void> {
    await this.client?.end();
  }

  /** Read the seeded tool catalog; reservations draw their tool lines from it. */
  async loadToolCatalog(): Promise<void> {
    const result = await this.client!.query<ToolType>(
      `SELECT id, display_name, is_qty_managed, total_quantity
         FROM public.tool_types ORDER BY id`,
    );
    this.toolTypes = result.rows;
    if (this.toolTypes.length === 0) {
      throw new Error('No tool types found: run the init scripts (06_neh_mock_data.sql) first.');
    }
    console.log(`Found ${this.toolTypes.length} seeded tool types`);
  }

  generate(): void {
    this.reset();
    const borrowers = this.generateBorrowers();
    const approved = borrowers.filter(b => b.status === 'approved');
    this.generateReservations(approved);
    this.generateTrainingRecords(approved);
    this.finish();
    console.log(
      `Generated ${borrowers.length} borrowers (${approved.length} approved), ` +
        `${this.config.reservations + this.config.currentMonthReservations} reservations, ` +
        `${this.config.trainingRecords} training records`,
    );
  }

  /** Remove the previous run's rows. Seeded data has no mock email, so it stays. */
  private reset(): void {
    this.statements.push(`-- Remove rows from an earlier run
DELETE FROM public.tool_reservation_checkouts
 WHERE tool_reservation_id IN (SELECT id FROM public.tool_reservations WHERE borrower_id IN (${MOCK_BORROWER_IDS}));
DELETE FROM metadata.guided_form_progress
 WHERE guided_form_key = 'tool_reservation'
   AND parent_id IN (SELECT id FROM public.tool_reservations WHERE borrower_id IN (${MOCK_BORROWER_IDS}));
DELETE FROM public.tool_reservations WHERE borrower_id IN (${MOCK_BORROWER_IDS});
DELETE FROM public.training_records WHERE borrower_id IN (${MOCK_BORROWER_IDS});
DELETE FROM public.borrowers WHERE id IN (${MOCK_BORROWER_IDS});
DELETE FROM metadata.civic_os_users
 WHERE id IN (SELECT id FROM metadata.civic_os_users_private WHERE email LIKE '%@${MOCK_EMAIL_DOMAIN}');`);
  }

  /**
   * Users first: inserting a user creates its borrower record (pending) and the
   * private row fills in phone and email. The final status is then written with
   * triggers off, so no approval emails are queued for people who do not exist.
   */
  private generateBorrowers(): MockBorrower[] {
    const borrowers: MockBorrower[] = [];
    const statusWeights: Array<{ weight: number; value: MockBorrower['status'] }> = [
      { weight: 80, value: 'approved' },
      { weight: 10, value: 'pending' },
      { weight: 5, value: 'rejected' },
      { weight: 5, value: 'barred' },
    ];
    const typeWeights = [
      { weight: 75, value: 'resident' },
      { weight: 15, value: 'non_resident' },
      { weight: 10, value: 'volunteer_group' },
    ];
    const zips = ['48503', '48504', '48505', '48506', '48507'];

    for (let i = 0; i < this.config.borrowers; i++) {
      const firstName = faker.person.firstName();
      const lastName = faker.person.lastName();
      const userId = faker.string.uuid();
      // The first five are always approved, so the reports have enough people.
      const borrowerStatus = i < 5 ? 'approved' : faker.helpers.weightedArrayElement(statusWeights);
      const email = `${firstName}.${lastName}.${i + 1}@${MOCK_EMAIL_DOMAIN}`.toLowerCase();
      const phone = `810555${faker.string.numeric(4)}`;
      const joined = addDays(this.today, -faker.number.int({ min: 30, max: 30 * this.config.monthsOfHistory + 60 }));

      this.statements.push(`-- Borrower ${firstName} ${lastName}
INSERT INTO metadata.civic_os_users (id, display_name, created_at)
VALUES (${lit(userId)}, ${lit(`${firstName} ${lastName.charAt(0)}.`)}, ${lit(isoDate(joined))});
INSERT INTO metadata.civic_os_users_private (id, display_name, first_name, last_name, email, phone, created_at)
VALUES (${lit(userId)}, ${lit(`${firstName} ${lastName}`)}, ${lit(firstName)}, ${lit(lastName)}, ${lit(email)}, ${lit(phone)}, ${lit(isoDate(joined))});
SET LOCAL session_replication_role = replica;
UPDATE public.borrowers
   SET display_name = ${lit(`${firstName} ${lastName}`)},
       status_id = ${status('borrowers', borrowerStatus)},
       borrower_type = ${category('borrower_type', faker.helpers.weightedArrayElement(typeWeights))},
       phone_verified = ${borrowerStatus === 'approved'},
       street = ${lit(faker.location.streetAddress())},
       city = 'Flint', state = 'MI', zip = ${lit(faker.helpers.arrayElement(zips))},
       created_at = ${lit(isoDate(joined))}
 WHERE user_id = ${lit(userId)};
SET LOCAL session_replication_role = origin;`);

      borrowers.push({ userId, firstName, lastName, status: borrowerStatus });
    }
    return borrowers;
  }

  /**
   * Reservations over the configured history, plus a group served this month.
   * A past reservation mostly ends completed; one around today is checked out;
   * a future one is approved or pending. Active ones never share a day, so the
   * inserted data never contradicts the overlap check it skips.
   */
  private generateReservations(approved: MockBorrower[]): void {
    if (approved.length === 0) return;
    const usedActiveDays = new Set<string>();
    const historyDays = 30 * this.config.monthsOfHistory;
    const monthStart = new Date(Date.UTC(this.today.getUTCFullYear(), this.today.getUTCMonth(), 1));
    const daysIntoMonth = Math.round((this.today.getTime() - monthStart.getTime()) / 86_400_000);

    const dates: Date[] = [];
    for (let i = 0; i < this.config.reservations; i++) {
      // Skewed toward recent months, with about one in twelve in the next 30 days.
      const ahead = faker.number.int({ min: 1, max: 12 }) === 1;
      const offset = ahead
        ? faker.number.int({ min: 1, max: 30 })
        : -Math.floor(Math.pow(faker.number.float({ min: 0, max: 1 }), 1.4) * historyDays);
      dates.push(addDays(this.today, offset));
    }
    // This month's group: spread over the days already past, one per borrower
    // where possible, so the monthly borrower count clears suppression.
    const monthBorrowers = faker.helpers.shuffle([...approved]);
    for (let i = 0; i < this.config.currentMonthReservations; i++) {
      dates.push(addDays(monthStart, faker.number.int({ min: 0, max: Math.max(daysIntoMonth - 1, 0) })));
    }

    dates.forEach((reservedDate, i) => {
      const inMonthGroup = i >= this.config.reservations;
      const borrower = inMonthGroup
        ? monthBorrowers[(i - this.config.reservations) % monthBorrowers.length]
        : faker.helpers.arrayElement(approved);
      let workflow = this.workflowFor(reservedDate, inMonthGroup);
      const day = isoDate(reservedDate);
      if (workflow === 'approved' || workflow === 'checked_out') {
        if (usedActiveDays.has(day)) workflow = workflow === 'approved' ? 'pending' : 'returned';
        else usedActiveDays.add(day);
      }
      this.pushReservation(borrower, reservedDate, workflow);
    });
  }

  private workflowFor(reservedDate: Date, served: boolean): WorkflowStatus {
    const daysFromToday = Math.round((reservedDate.getTime() - this.today.getTime()) / 86_400_000);
    if (daysFromToday > 0) {
      return faker.helpers.weightedArrayElement([
        { weight: 60, value: 'approved' as const },
        { weight: 30, value: 'pending' as const },
        { weight: 10, value: 'cancelled' as const },
      ]);
    }
    if (daysFromToday >= -1) return 'checked_out';
    if (daysFromToday >= -7) {
      return faker.helpers.weightedArrayElement([
        { weight: 60, value: 'returned' as const },
        { weight: 40, value: 'completed' as const },
      ]);
    }
    if (served) return 'completed';
    return faker.helpers.weightedArrayElement([
      { weight: 78, value: 'completed' as const },
      { weight: 10, value: 'cancelled' as const },
      { weight: 8, value: 'denied' as const },
      { weight: 4, value: 'returned' as const },
    ]);
  }

  private pickToolLines(): Array<{ tool: ToolType; quantity: number }> {
    const count = faker.helpers.weightedArrayElement([
      { weight: 55, value: 1 },
      { weight: 30, value: 2 },
      { weight: 15, value: 3 },
    ]);
    return faker.helpers.arrayElements(this.toolTypes, count).map(tool => ({
      tool,
      quantity: tool.is_qty_managed
        ? faker.number.int({ min: 1, max: Math.max(1, Math.min(4, tool.total_quantity ?? 1)) })
        : 1,
    }));
  }

  /** One statement: the reservation, its two steps, tool lines, progress and checkout. */
  private pushReservation(borrower: MockBorrower, reservedDate: Date, workflow: WorkflowStatus): void {
    const day = isoDate(reservedDate);
    const created = addDays(reservedDate, -faker.number.int({ min: 2, max: 21 }));
    const createdAt = `${isoDate(created)} ${String(faker.number.int({ min: 8, max: 20 })).padStart(2, '0')}:${String(faker.number.int({ min: 0, max: 59 })).padStart(2, '0')}`;
    const days = faker.helpers.weightedArrayElement([
      { weight: 70, value: 1 },
      { weight: 20, value: 2 },
      { weight: 10, value: 3 },
    ]);
    const lines = this.pickToolLines();
    const delivery = faker.number.int({ min: 1, max: 100 }) <= 15;
    const notes = faker.helpers.maybe(
      () =>
        faker.helpers.arrayElement([
          'Clearing the vacant lot next door.',
          'Block club cleanup day.',
          'Spring garden prep.',
          'Fall leaf cleanup with neighbors.',
          'Community garden beds.',
          'Sidewalk and curb cleanup.',
        ]),
      { probability: 0.5 },
    );
    const site = faker.helpers.arrayElement([
      `Vacant lot at ${faker.location.streetAddress()}`,
      `Side yard at ${faker.location.streetAddress()}`,
      `Community garden on ${faker.location.street()}`,
      `Alley behind ${faker.location.streetAddress()}`,
    ]);

    const itemValues = lines
      .map(l => `(${l.tool.id}, ${l.quantity})`)
      .join(', ');

    const checkoutStatus =
      workflow === 'checked_out'
        ? 'checked_out'
        : workflow === 'returned' || workflow === 'completed'
          ? faker.number.int({ min: 1, max: 100 }) <= 5
            ? 'returned_damaged'
            : 'returned'
          : null;
    const checkout = checkoutStatus
      ? `,
ck AS (
  INSERT INTO public.tool_reservation_checkouts
    (tool_reservation_id, checkout_notes, return_notes, damage_reported, status_id, created_at)
  SELECT r.id, 'Picked up at the hub.',
         ${checkoutStatus === 'checked_out' ? 'NULL' : lit(checkoutStatus === 'returned_damaged' ? 'Returned with damage; logged for repair.' : 'Returned clean.')},
         ${checkoutStatus === 'returned_damaged'},
         ${status('tool_reservation_checkouts', checkoutStatus)}, ${lit(day)}::timestamptz
    FROM r
)`
      : '';

    this.statements.push(`-- Reservation ${day} (${workflow}) for ${borrower.firstName} ${borrower.lastName}
WITH r AS (
  INSERT INTO public.tool_reservations
    (borrower_id, reserved_date, timeslot, guided_form_status_id, workflow_status_id,
     delivery_required, notes, site_review_completed, created_by, submitted_at, created_at, updated_at)
  VALUES (
    ${borrowerOf(borrower.userId)}, ${lit(day)},
    tstzrange((${lit(day)}::date + time '09:00') AT TIME ZONE ${lit(TIME_ZONE)},
              (${lit(day)}::date + ${days} + time '17:00') AT TIME ZONE ${lit(TIME_ZONE)}),
    ${status('guided_form', 'submitted')}, ${status('tool_reservations', workflow)},
    ${delivery}, ${lit(notes)}, ${workflow === 'completed'}, ${lit(borrower.userId)},
    (${lit(createdAt)}::timestamp AT TIME ZONE ${lit(TIME_ZONE)}) + interval '6 minutes',
    ${lit(createdAt)}::timestamp AT TIME ZONE ${lit(TIME_ZONE)},
    ${lit(createdAt)}::timestamp AT TIME ZONE ${lit(TIME_ZONE)}
  )
  RETURNING id, submitted_at
),
t AS (
  INSERT INTO public.tool_reservation_tools (tool_reservation_id, guided_form_status_id)
  SELECT r.id, ${status('guided_form', 'complete')} FROM r
  RETURNING id
),
items AS (
  INSERT INTO public.tool_reservation_tool_items (tool_reservation_tools_id, tool_type_id, quantity)
  SELECT t.id, v.tool_type_id, v.quantity FROM t, (VALUES ${itemValues}) AS v(tool_type_id, quantity)
),
ws AS (
  INSERT INTO public.tool_reservation_work_site (tool_reservation_id, site_description, guided_form_status_id)
  SELECT r.id, ${lit(site)}, ${status('guided_form', 'complete')} FROM r
),
progress AS (
  INSERT INTO metadata.guided_form_progress (guided_form_key, parent_id, step_key, completed_at, completed_by, submitted_at)
  SELECT 'tool_reservation', r.id, s.step_key, r.submitted_at, ${lit(borrower.userId)}::uuid, r.submitted_at
    FROM r, (VALUES ('__parent__'), ('tools'), ('work_site')) AS s(step_key)
)${checkout}
SELECT 1;`);
  }

  private generateTrainingRecords(approved: MockBorrower[]): void {
    if (approved.length === 0) return;
    const types = [
      { key: 'general_safety', name: 'General Safety' },
      { key: 'zero_turn_mower', name: 'Zero-Turn Mower' },
      { key: 'brush_hog', name: 'Brush Hog' },
      { key: 'tiller', name: 'Tiller' },
    ];
    const trainers = ['Hub staff', 'Volunteer lead', 'Tool library coordinator'];
    const seen = new Set<string>();
    for (let i = 0; i < this.config.trainingRecords; i++) {
      const borrower = faker.helpers.arrayElement(approved);
      const type = faker.helpers.arrayElement(types);
      if (seen.has(`${borrower.userId}:${type.key}`)) continue;
      seen.add(`${borrower.userId}:${type.key}`);
      const earned = addDays(this.today, -faker.number.int({ min: 10, max: 30 * this.config.monthsOfHistory + 180 }));
      const expiry = addDays(earned, 730);
      const trainingStatus = expiry < this.today ? 'expired' : 'active';
      this.statements.push(`INSERT INTO public.training_records
  (display_name, borrower_id, training_type, date_earned, expiry_date, trainer, status_id)
VALUES (${lit(`${type.name} - ${borrower.firstName} ${borrower.lastName}`)}, ${borrowerOf(borrower.userId)},
        ${category('training_type', type.key)}, ${lit(isoDate(earned))}, ${lit(isoDate(expiry))},
        ${lit(faker.helpers.arrayElement(trainers))}, ${status('training_records', trainingStatus)});`);
    }
  }

  /**
   * The reservation display name lists its tools once it leaves pending, which
   * its trigger does on UPDATE; inserted rows get the same name here. Checkout
   * names follow their reservation, as 20_neh_checkout_display_name.sql does.
   */
  private finish(): void {
    this.statements.push(`-- Display names, as the workflow triggers would have written them
SET LOCAL session_replication_role = replica;
UPDATE public.tool_reservations r
   SET display_name = b.display_name || ' — ' || (
         SELECT string_agg(CASE WHEN q.qty > 1 THEN q.tool_name || ' x' || q.qty ELSE q.tool_name END,
                           ', ' ORDER BY q.tool_name)
           FROM (SELECT tt.display_name AS tool_name, SUM(i.quantity) AS qty
                   FROM public.tool_reservation_tool_items i
                   JOIN public.tool_reservation_tools t ON t.id = i.tool_reservation_tools_id
                   JOIN public.tool_types tt ON tt.id = i.tool_type_id
                  WHERE t.tool_reservation_id = r.id
                  GROUP BY tt.display_name) q)
  FROM public.borrowers b
 WHERE b.id = r.borrower_id
   AND r.borrower_id IN (${MOCK_BORROWER_IDS})
   AND r.workflow_status_id <> ${status('tool_reservations', 'pending')};
UPDATE public.tool_reservation_checkouts c
   SET display_name = 'Checkout - ' || r.display_name
  FROM public.tool_reservations r
 WHERE r.id = c.tool_reservation_id
   AND r.borrower_id IN (${MOCK_BORROWER_IDS});
SET LOCAL session_replication_role = origin;`);
  }

  /** All statements in one transaction: a failure leaves the database as it was. */
  async insertDirectly(): Promise<void> {
    try {
      await this.client!.query('BEGIN');
      for (const sql of this.statements) {
        await this.client!.query(sql);
      }
      await this.client!.query('COMMIT');
      await this.client!.query(`NOTIFY pgrst, 'reload schema'`);
      console.log('Mock data inserted');
    } catch (error) {
      await this.client!.query('ROLLBACK');
      throw error;
    }
  }

  saveSqlFile(): void {
    const outputPath = path.resolve(__dirname, this.config.outputPath);
    const content = `-- =====================================================
-- Mock Data for the Neighborhood Engagement Hub
-- Generated at: ${new Date().toISOString()} (seed ${this.config.seed})
-- Re-runnable: removes the rows of users @${MOCK_EMAIL_DOMAIN} first.
-- Runs as a superuser (session_replication_role).
-- =====================================================

BEGIN;

${this.statements.join('\n\n')}

COMMIT;

NOTIFY pgrst, 'reload schema';
`;
    fs.writeFileSync(outputPath, content);
    console.log(`SQL file saved to: ${outputPath}`);
  }
}

async function main(): Promise<void> {
  const args = process.argv.slice(2);
  const sqlOnly = args.includes('--sql');

  const configPath = path.join(__dirname, 'mock-data-config.json');
  const userConfig: Partial<MockDataConfig> = fs.existsSync(configPath)
    ? JSON.parse(fs.readFileSync(configPath, 'utf-8'))
    : {};
  const generator = new NehMockDataGenerator({ ...DEFAULT_CONFIG, ...userConfig });

  try {
    // Both modes read the seeded tool catalog, so both need the database.
    await generator.connect();
    await generator.loadToolCatalog();
    generator.generate();
    if (sqlOnly) {
      generator.saveSqlFile();
    } else {
      await generator.insertDirectly();
    }
  } catch (error) {
    console.error('Error generating mock data:', error);
    process.exitCode = 1;
  } finally {
    await generator.disconnect();
  }
}

main();
