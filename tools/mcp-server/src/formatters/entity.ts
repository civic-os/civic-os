/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: AGPL-3.0-or-later
 *
 * Shared entity labels for tool and resource output.
 */

import type { SchemaEntity } from '../interfaces.js';

/**
 * ` (turned off)` for an entity an admin or the deployment role turned off (v0.100.0), else ''.
 * Only admins receive turned-off entities from `schema_entities`, so only their output carries it.
 */
export function turnedOffSuffix(entity: Pick<SchemaEntity, 'is_enabled'>): string {
  return entity.is_enabled === false ? ' (turned off)' : '';
}

/** The note describe_entity and the entity resource show under the title of a turned-off entity. */
export const TURNED_OFF_NOTE =
  'This entity is turned off: only admins can see and use it. Other users, and their MCP sessions, do not see it.';
