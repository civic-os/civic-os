/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: Apache-2.0
 */

/** Sidebar menu rules: build the visible tree, preview it for one role, validate a tree, find the active branch. */
export { buildMenu, MAX_MENU_DEPTH, MENU_HEADING_KEY, menuBranchKeys, menuDashboardKey, menuNodesForRole, menuPlacementAllowed, validateMenuTree } from './build-menu.js';
export type { MenuTarget, MenuTreeError, MenuTreeErrorCode } from './build-menu.js';
