# Entity Action Buttons - Design & Implementation Guide

**Status**: Implemented (v0.18.0)
**Note**: This is a design document. For usage guide, see `docs/INTEGRATOR_GUIDE.md` (Entity Action Buttons section).
**Last Updated**: 2026-12-23

> **As built.** The SQL in this document matches the database as of v0.102.1. Permissions moved from protected RPCs to `metadata.entity_action_roles` in v0.18.1, and the button's enabled state has always been stored as `enabled_condition` (true = clickable). The Frontend Implementation section is the original Angular sketch; conditions are now evaluated in `packages/core/src/facades/record-viewer.ts`.

## Overview

Entity action buttons provide a metadata-driven system for executing PostgreSQL RPC functions directly from the UI. Actions appear as buttons on Detail pages, with configurable visibility, disabled states, permissions, and post-action behavior controlled by RPC return values.

## Key Design Principles

1. **RPC-Driven Behavior**: The RPC function controls success messages, error messages, and navigation through its return value
2. **Dual Control**: Both visibility (hide/show) and disabled state (clickable/non-clickable) can be configured
3. **Per-Action Permissions**: Granular role-based access control for each action
4. **Condition-Based UI**: Buttons adapt to entity state using metadata expressions
5. **Consistent UX**: Follows existing Civic OS patterns (OnPush, signals, async pipe, modals)

## Architecture

### Permission Model

**Per-Action Permission System** (parallel to table permissions, v0.18.1+):

```
metadata.entity_action_roles
  ├─ entity_action_id (FK to metadata.entity_actions)
  └─ role_id (FK to metadata.roles)

public.has_entity_action_permission(p_action_id INT) → BOOLEAN
```

**Permission Check Logic**:
- Admins can use every action
- Anyone else needs a role with a row in `entity_action_roles` for that action
- An action with no rows is available to admins only

This decides whether the button shows (`can_execute` in `schema_entity_actions`). It does not protect the function: anyone with `EXECUTE` can call the RPC directly, so the RPC must check permission itself.

### Metadata Model

**Primary Table**: `metadata.entity_actions`

```sql
CREATE TABLE metadata.entity_actions (
  id SERIAL PRIMARY KEY,
  table_name NAME NOT NULL,
  action_name VARCHAR(100) NOT NULL,  -- Unique identifier (e.g., 'approve_fix')
  display_name TEXT NOT NULL,         -- Button label
  description TEXT,                   -- Tooltip text
  rpc_function NAME NOT NULL,         -- PostgreSQL function to call

  -- Visual styling
  icon VARCHAR(50),                   -- Material Symbols icon name
  button_style VARCHAR(20) NOT NULL DEFAULT 'primary',
  sort_order INT NOT NULL DEFAULT 0,

  -- Confirmation modal
  requires_confirmation BOOLEAN NOT NULL DEFAULT FALSE,
  confirmation_message TEXT,          -- Required when requires_confirmation is true

  -- Visibility & Enabled State (evaluated client-side)
  visibility_condition JSONB,         -- When to SHOW the button (NULL = always)
  enabled_condition JSONB,            -- When the button is CLICKABLE (NULL = always)
  disabled_tooltip TEXT,              -- Tooltip when button is disabled

  -- Post-action defaults (can be overridden by RPC return value)
  default_success_message TEXT,
  default_navigate_to TEXT,           -- Optional navigation after success
  refresh_after_action BOOLEAN NOT NULL DEFAULT TRUE,

  -- Page placement
  show_on_detail BOOLEAN NOT NULL DEFAULT TRUE,

  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  UNIQUE (table_name, action_name),
  CHECK (button_style IN ('primary', 'secondary', 'accent', 'success', 'warning', 'error', 'ghost')),
  CHECK (NOT requires_confirmation OR confirmation_message IS NOT NULL)
);
```

**Condition Format**: JSONB expression evaluated against entity data

```json
{
  "field": "status",
  "operator": "eq",
  "value": "pending"
}
```

**Supported Operators**:
- `eq`, `ne`: Equality/inequality
- `gt`, `lt`, `gte`, `lte`: Numeric comparison
- `in`: Array membership (e.g., `"value": ["pending", "review"]`)
- `is_null`, `is_not_null`: Null checks

**Visibility vs Enabled**:
- **visibility_condition**: When false, button does NOT render at all
- **enabled_condition**: When false, button renders but is grayed out and non-clickable
- Use **visibility** for: Actions that never apply (e.g., "Approve" on rejected records)
- Use **enabled** for: Actions that might apply later (e.g., "Submit" when form incomplete)

### View: `schema_entity_actions`

The view returns one row per action with `show_on_detail = true`, ordered by `table_name, sort_order`. It selects the columns above with labels and messages translated through `metadata.t()`, and adds:

- `can_execute`: `has_entity_action_permission(id)`
- `parameters`: a JSON array of the action's `entity_action_params` rows (v0.32.0, see [Action Parameters](#action-parameters-v0320))

## RPC Function Contract

### Standard Signature

All entity action RPCs MUST follow this pattern:

```sql
CREATE OR REPLACE FUNCTION <action_name>(p_entity_id <PRIMARY_KEY_TYPE>)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, metadata, pg_catalog
AS $$
DECLARE
  -- Local variables
BEGIN
  -- 1. Permission check. The function runs with definer rights, so RLS does not apply:
  --    if the caller may act on only some rows, check the row here as well.
  IF NOT has_permission('<table_name>', 'update') THEN
    RETURN jsonb_build_object(
      'success', false,
      'message', 'Permission denied'
    );
  END IF;

  -- 2. State validation
  -- Check if action is valid for current entity state

  -- 3. Execute business logic
  -- Update records, create related records, etc.

  -- 4. Return result
  RETURN jsonb_build_object(
    'success', true,
    'message', 'Custom success message',
    'navigate_to', '/view/some_table/123',  -- Optional
    'refresh', true  -- Optional, defaults to metadata setting
  );
END;
$$;

REVOKE EXECUTE ON FUNCTION <action_name>(<PRIMARY_KEY_TYPE>) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION <action_name>(<PRIMARY_KEY_TYPE>) TO authenticated;
```

### Writing a System Note from an Action

An action can record what it did with `create_entity_note(..., p_note_type := 'system')`. The action must be `SECURITY DEFINER`, as in the standard signature above, and check its caller first. An action that runs with the caller's rights looks the same to the database as a direct API call, so since v0.104.1 its system note is refused with `42501` and everything else the action did rolls back. A trigger may write a system note either way. See `docs/INTEGRATOR_GUIDE.md` (System Notes).

### Return Value Schema

**Success Response**:
```json
{
  "success": true,
  "message": "Bid approved successfully",
  "navigate_to": "/view/bids",
  "refresh": true,
  "data": {
    "any": "additional data for UI"
  }
}
```

**Error Response**:
```json
{
  "success": false,
  "message": "Cannot approve bid in 'rejected' status"
}
```

### Return Value Priority

When RPC returns a value, it OVERRIDES metadata defaults:

1. **message**: RPC `message` field → `default_success_message` → "Action completed successfully"
2. **navigate_to**: RPC `navigate_to` field → `default_navigate_to` → Stay on page
3. **refresh**: RPC `refresh` field → `refresh_after_action` → true

This allows RPCs to make context-sensitive decisions (e.g., navigate to created record ID).

## Frontend Implementation

### TypeScript Interfaces

**File**: `src/app/interfaces/entity.ts`

```typescript
export interface EntityAction {
  id: number;
  table_name: string;
  action_name: string;
  display_name: string;
  description?: string;
  rpc_function: string;
  icon?: string;
  button_style: 'primary' | 'secondary' | 'accent' | 'success' | 'warning' | 'error';
  sort_order: number;
  requires_confirmation: boolean;
  confirmation_message?: string;
  visibility_condition?: VisibilityCondition;
  enabled_condition?: VisibilityCondition;
  disabled_tooltip?: string;
  default_success_message?: string;
  default_navigate_to?: string;
  refresh_after_action: boolean;
  can_execute: boolean;  // From permission check in view
}

export interface VisibilityCondition {
  field: string;
  operator: 'eq' | 'ne' | 'gt' | 'lt' | 'gte' | 'lte' | 'in' | 'is_null' | 'is_not_null';
  value?: any;
}

export interface EntityActionResult {
  success: boolean;
  message: string;
  navigate_to?: string;
  refresh?: boolean;
  data?: any;
}
```

### Condition Evaluator

**New File**: `src/app/utils/condition-evaluator.ts`

```typescript
import { VisibilityCondition } from '../interfaces/entity';

/**
 * Evaluates a visibility or enabled condition against entity data.
 * Returns true if condition is satisfied, false otherwise.
 * If no condition provided, returns true (always visible/enabled).
 */
export function evaluateCondition(
  condition: VisibilityCondition | undefined,
  entityData: any
): boolean {
  if (!condition) return true;

  const { field, operator, value } = condition;
  const fieldValue = entityData[field];

  switch (operator) {
    case 'eq':
      return fieldValue === value;
    case 'ne':
      return fieldValue !== value;
    case 'gt':
      return fieldValue > value;
    case 'lt':
      return fieldValue < value;
    case 'gte':
      return fieldValue >= value;
    case 'lte':
      return fieldValue <= value;
    case 'in':
      return Array.isArray(value) && value.includes(fieldValue);
    case 'is_null':
      return fieldValue === null || fieldValue === undefined;
    case 'is_not_null':
      return fieldValue !== null && fieldValue !== undefined;
    default:
      console.warn(`Unknown operator: ${operator}`);
      return false;
  }
}
```

**Unit Tests**: `src/app/utils/condition-evaluator.spec.ts`

```typescript
describe('evaluateCondition', () => {
  it('should return true when no condition provided', () => {
    expect(evaluateCondition(undefined, {})).toBe(true);
  });

  it('should evaluate equality', () => {
    const data = { status: 'pending' };
    const condition = { field: 'status', operator: 'eq' as const, value: 'pending' };
    expect(evaluateCondition(condition, data)).toBe(true);
  });

  it('should evaluate "in" operator', () => {
    const data = { status: 'review' };
    const condition = { field: 'status', operator: 'in' as const, value: ['pending', 'review'] };
    expect(evaluateCondition(condition, data)).toBe(true);
  });

  // ... more tests for all operators
});
```

### DataService Updates

**File**: `src/app/services/data.service.ts`

Add method after `refreshCurrentUser()`:

```typescript
/**
 * Execute a PostgreSQL RPC function with parameters.
 * Used for entity actions and other backend operations.
 *
 * @param functionName - The PostgreSQL function name
 * @param params - Parameters to pass (must match function signature)
 * @returns Observable<ApiResponse> with success/error and optional data
 */
public executeRpc(
  functionName: string,
  params: Record<string, any> = {}
): Observable<ApiResponse> {
  return this.http.post(getPostgrestUrl() + 'rpc/' + functionName, params)
    .pipe(
      catchError((err) => this.parseApiError(err)),
      map((response) => {
        // If catchError already returned error response, pass through
        if (response && typeof response === 'object' && 'success' in response && response.success === false) {
          return response as ApiResponse;
        }
        // Otherwise, wrap successful response
        return <ApiResponse>{success: true, body: response};
      }),
    );
}
```

### SchemaService Updates

**File**: `src/app/services/schema.service.ts`

Add method in appropriate location:

```typescript
/**
 * Get all actions configured for a specific entity.
 * Returns actions with permission checks already applied.
 *
 * @param tableName - The entity table name
 * @returns Observable<EntityAction[]> sorted by sort_order
 */
public getEntityActions(tableName: string): Observable<EntityAction[]> {
  return this.http.get<EntityAction[]>(
    getPostgrestUrl() + 'schema_entity_actions',
    {
      params: {
        table_name: `eq.${tableName}`,
        order: 'sort_order.asc'
      }
    }
  );
}
```

### DetailPage Updates

**File**: `src/app/pages/detail/detail.page.ts`

#### Add Imports

```typescript
import { evaluateCondition } from '../../utils/condition-evaluator';
import type { EntityAction, EntityActionResult } from '../../interfaces/entity';
```

#### Add Properties

```typescript
// Entity actions
actions$!: Observable<EntityAction[]>;
visibleActions$!: Observable<EntityAction[]>;

// Action modal state
showActionModal = signal(false);
currentAction = signal<EntityAction | undefined>(undefined);
actionLoading = signal(false);
actionError = signal<string | undefined>(undefined);
actionSuccess = signal<string | undefined>(undefined);
```

#### Update ngOnInit

```typescript
ngOnInit() {
  // ... existing code ...

  // Load entity actions
  this.actions$ = this.entity$.pipe(
    switchMap(entity => this.schema.getEntityActions(entity.table_name)),
    shareReplay(1)
  );

  // Filter actions by permission and visibility condition
  this.visibleActions$ = combineLatest([this.actions$, this.data$]).pipe(
    map(([actions, data]) =>
      actions.filter(action =>
        action.can_execute &&
        evaluateCondition(action.visibility_condition, data)
      )
    )
  );
}
```

#### Add Action Methods

```typescript
/**
 * Opens the confirmation modal for an entity action.
 */
openActionModal(action: EntityAction) {
  this.currentAction.set(action);
  this.actionError.set(undefined);
  this.actionSuccess.set(undefined);
  this.showActionModal.set(true);
}

/**
 * Closes the action modal and resets state.
 */
closeActionModal() {
  this.showActionModal.set(false);
  this.currentAction.set(undefined);
}

/**
 * Checks if an action should be disabled based on its enabled_condition.
 */
isActionDisabled(action: EntityAction, data: any): boolean {
  return !evaluateCondition(action.enabled_condition, data);
}

/**
 * Executes the selected action's RPC function.
 * Handles success/error, messages, navigation, and data refresh.
 */
confirmAction() {
  const action = this.currentAction();
  if (!action || !this.entityId) return;

  this.actionLoading.set(true);
  this.actionError.set(undefined);

  this.data.executeRpc(action.rpc_function, {
    p_entity_id: this.entityId
  }).subscribe({
    next: (response) => {
      this.actionLoading.set(false);

      if (response.success) {
        const result = response.body as EntityActionResult;

        // Determine success message (RPC > metadata > default)
        const message = result?.message || action.default_success_message || 'Action completed successfully';
        this.actionSuccess.set(message);

        // Determine navigation (RPC > metadata > none)
        const navigateTo = result?.navigate_to || action.default_navigate_to;

        // Determine refresh (RPC > metadata default)
        const shouldRefresh = result?.refresh !== undefined
          ? result.refresh
          : action.refresh_after_action;

        // Close modal after brief delay to show success message
        setTimeout(() => {
          this.closeActionModal();

          // Refresh data if needed
          if (shouldRefresh && !navigateTo) {
            this.loadData();
          }

          // Navigate if specified
          if (navigateTo) {
            this.router.navigate([navigateTo]);
          }
        }, 1500);  // handle kept in actionAutoCloseTimer (see below)
      } else {
        // Show error message from RPC or API
        this.actionError.set(response.error?.humanMessage || 'Action failed');
      }
    },
    error: () => {
      this.actionLoading.set(false);
      this.actionError.set('An unexpected error occurred. Please try again.');
    }
  });
}
```

**Auto-close timer lifecycle (v0.76.7)**: The 1.5 s auto-close belongs to the record the action ran on. `DetailPage` and `EntityActionPanelComponent` keep its handle and clear it on `NavigationStart` and on destroy, so a user who navigates away (including to another record, which reuses `DetailPage`) is not pulled back to `navigate_to`, and no refresh runs against the record they moved to. On `NavigationStart` the pending success modal is closed too, so it does not stay open on the next record. Closing the modal by hand within the 1.5 s does not cancel it: the action succeeded, so its navigation or refresh still applies.

### DetailPage Template Updates

**File**: `src/app/pages/detail/detail.page.html`

#### Add Action Buttons (after Edit/Delete buttons)

```html
<!-- Entity Actions -->
@if (visibleActions$ | async; as actions) {
  @if (data$ | async; as data) {
    @for (action of actions; track action.id) {
      <button
        class="btn btn-{{action.button_style}}"
        (click)="openActionModal(action)"
        [disabled]="isActionDisabled(action, data)"
        [title]="isActionDisabled(action, data) ? action.disabled_tooltip : action.description">
        @if (action.icon) {
          <span class="material-symbols-outlined">{{action.icon}}</span>
        }
        {{action.display_name}}
      </button>
    }
  }
}
```

#### Add Action Modal (at end of template)

```html
<!-- Action Confirmation Modal -->
@if (showActionModal()) {
  <div class="modal modal-open">
    <div class="modal-box">
      @if (currentAction(); as action) {
        <h3 class="font-bold text-lg mb-4">{{action.display_name}}</h3>

        @if (actionError()) {
          <div class="alert alert-error mb-4">
            <span class="material-symbols-outlined">error</span>
            <span>{{ actionError() }}</span>
          </div>
        }

        @if (actionSuccess()) {
          <div class="alert alert-success mb-4">
            <span class="material-symbols-outlined">check_circle</span>
            <span>{{ actionSuccess() }}</span>
          </div>
        } @else {
          <!-- Confirmation message -->
          <p class="mb-6">
            {{ action.confirmation_message || 'Are you sure you want to perform this action?' }}
          </p>

          <!-- Action buttons -->
          <div class="modal-action">
            <button
              class="btn"
              (click)="closeActionModal()"
              [disabled]="actionLoading()">
              Cancel
            </button>
            <button
              class="btn btn-{{action.button_style}}"
              (click)="confirmAction()"
              [disabled]="actionLoading()">
              @if (actionLoading()) {
                <span class="loading loading-spinner loading-sm"></span>
                Processing...
              } @else {
                @if (action.icon) {
                  <span class="material-symbols-outlined">{{action.icon}}</span>
                }
                Confirm
              }
            </button>
          </div>
        }
      }
    </div>
  </div>
}
```

## Database Migrations

In `postgres/migrations/deploy/`:

| Migration | Change |
|-----------|--------|
| `v0-18-0-entity-actions.sql` | `metadata.entity_actions` and `schema_entity_actions` |
| `v0-18-1-refactor-entity-action-permissions.sql` | Permissions per action (`entity_action_roles`), replacing `protected_rpcs` and `protected_rpc_roles` |
| `v0-32-0-entity-action-params.sql` | Action parameters |
| `v0-41-1-add-category-action-param-type.sql` | `category` parameter type |
| `v0-54-0-action-param-options-rpc.sql` | `options_source_rpc` and `depends_on_params` |
| `v0-55-0-photo-gallery-action-param.sql` | `photo_gallery` parameter type |
| `v0-65-6-fix-entity-action-role-key.sql` | Match roles by `role_key` |

## Example Implementation: Pothole Approval

### 1. Create the Functions and Actions

An illustration, not part of the Pot Hole example. It assumes an `issues` table with a `status_id` column on an `issue` status type that has the keys `pending`, `approved` and `rejected`. For working actions see `examples/staff-portal/init-scripts/04_staff_portal_actions.sql`.

```sql
-- ============================================================
-- Example: Approve Pothole Fix Action
-- ============================================================

CREATE OR REPLACE FUNCTION public.approve_pothole_fix(p_entity_id BIGINT)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, metadata, pg_catalog
AS $$
DECLARE
  v_issue_name TEXT;
BEGIN
  -- Permission check
  IF NOT has_permission('issues', 'update') THEN
    RETURN jsonb_build_object(
      'success', false,
      'message', 'You do not have permission to approve fixes'
    );
  END IF;

  -- State validation and update in one statement
  UPDATE issues
  SET status_id = get_status_id('issue', 'approved')
  WHERE id = p_entity_id
    AND status_id = get_status_id('issue', 'pending')
  RETURNING display_name INTO v_issue_name;

  IF NOT FOUND THEN
    RETURN jsonb_build_object(
      'success', false,
      'message', 'Only pending potholes can be approved'
    );
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'message', 'Pothole "' || v_issue_name || '" approved successfully!',
    'refresh', true
  );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.approve_pothole_fix(BIGINT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.approve_pothole_fix(BIGINT) TO authenticated;

INSERT INTO metadata.entity_actions (
  table_name, action_name, display_name, description, rpc_function,
  icon, button_style, sort_order,
  requires_confirmation, confirmation_message, default_success_message,
  visibility_condition, enabled_condition, disabled_tooltip
) VALUES (
  'issues', 'approve_fix', 'Approve Fix', 'Approve this pothole repair request', 'approve_pothole_fix',
  'check_circle', 'success', 10,
  true, 'Are you sure you want to approve this pothole repair?', 'Pothole approved!',
  '{"field": "status_id.status_key", "operator": "ne", "value": "approved"}',  -- Hide if already approved
  '{"field": "status_id.status_key", "operator": "eq", "value": "pending"}',   -- Clickable only while pending
  'Only pending potholes can be approved'
);

-- ============================================================
-- Example: Reject Action (similar pattern)
-- ============================================================

CREATE OR REPLACE FUNCTION public.reject_pothole_fix(p_entity_id BIGINT)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, metadata, pg_catalog
AS $$
BEGIN
  IF NOT has_permission('issues', 'update') THEN
    RETURN jsonb_build_object('success', false, 'message', 'Permission denied');
  END IF;

  UPDATE issues
  SET status_id = get_status_id('issue', 'rejected')
  WHERE id = p_entity_id
    AND status_id = get_status_id('issue', 'pending');

  IF NOT FOUND THEN
    RETURN jsonb_build_object(
      'success', false,
      'message', 'Only pending potholes can be rejected'
    );
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'message', 'Pothole rejected',
    'navigate_to', '/view/issues',  -- Navigate back to list
    'refresh', false  -- No need to refresh since we're navigating away
  );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.reject_pothole_fix(BIGINT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.reject_pothole_fix(BIGINT) TO authenticated;

INSERT INTO metadata.entity_actions (
  table_name, action_name, display_name, rpc_function,
  icon, button_style, sort_order,
  requires_confirmation, confirmation_message,
  visibility_condition, enabled_condition, disabled_tooltip
) VALUES (
  'issues', 'reject_fix', 'Reject', 'reject_pothole_fix',
  'cancel', 'error', 11,
  true, 'Are you sure you want to reject this pothole repair?',
  '{"field": "status_id.status_key", "operator": "ne", "value": "rejected"}',
  '{"field": "status_id.status_key", "operator": "eq", "value": "pending"}',
  'Only pending potholes can be rejected'
);

-- ============================================================
-- Show both buttons to editors (admins always see them)
-- ============================================================

INSERT INTO metadata.entity_action_roles (entity_action_id, role_id)
SELECT ea.id, r.id
FROM metadata.entity_actions ea
JOIN metadata.roles r ON r.role_key = 'editor'
WHERE ea.table_name = 'issues' AND ea.action_name IN ('approve_fix', 'reject_fix')
ON CONFLICT DO NOTHING;
```

### 2. Testing the Example

**Prerequisites**:
- User with the `editor` or `admin` role, and `update` permission on `issues` granted to that role (admins see every button, but `has_permission()` still needs the grant)
- Pothole record in the Pending status

**Test Flow**:
1. Navigate to Detail page for pending pothole
2. Verify "Approve Fix" button is visible and enabled (green)
3. Verify "Reject" button is visible and enabled (red)
4. Click "Approve Fix"
5. Confirm in modal
6. Verify success message displays
7. Verify page refreshes with updated status
8. Verify "Approve Fix" is hidden (already approved) and "Reject" is disabled (no longer pending)

## UI/UX Considerations

### Button Visibility States

| State | Condition | Visual | Tooltip | Clickable |
|-------|-----------|--------|---------|-----------|
| **Visible & Enabled** | `can_execute = true`, visibility passes, enabled passes | Full color | `description` | ✓ |
| **Visible & Disabled** | `can_execute = true`, visibility passes, enabled fails | Grayed out | `disabled_tooltip` | ✗ |
| **Hidden** | `can_execute = false` OR visibility fails | Not rendered | N/A | N/A |

### Styling Examples

**DaisyUI Button Styles**:
- `primary`: Blue - default actions
- `accent`: Purple - important actions
- `success`: Green - approve/confirm actions
- `warning`: Orange - caution actions
- `error`: Red - reject/delete actions
- `secondary`: Gray - less important actions

### Loading States

During RPC execution:
- Button shows spinner and "Processing..." text
- Cancel button is disabled
- User cannot close modal

After success:
- Success alert shows for 1.5 seconds
- Then modal closes
- Then navigation/refresh occurs

### Error Handling

**Display Hierarchy**:
1. RPC `message` field (from `success: false` response)
2. `ErrorService.parseToHuman()` for HTTP errors
3. Generic "An unexpected error occurred"

## Testing Strategy

### Unit Tests

**condition-evaluator.spec.ts**:
- Test all operators (eq, ne, gt, lt, in, is_null, etc.)
- Test undefined conditions (should return true)
- Test invalid operators (should return false)
- Test edge cases (null values, empty arrays)

**detail.page.spec.ts** (add tests):
- `isActionDisabled()` with various conditions
- `confirmAction()` success path
- `confirmAction()` error path
- RPC return value overrides metadata defaults

### Integration Tests

**E2E Test** (`e2e/entity-actions.spec.ts`):
```typescript
describe('Entity Actions', () => {
  it('should show action buttons with correct permissions', async () => {
    await loginAsRole('editor');
    await navigateTo('/detail/issues/1');
    await expect(page.getByRole('button', { name: 'Approve Fix' })).toBeVisible();
  });

  it('should disable button when condition not met', async () => {
    await navigateTo('/detail/issues/1'); // Approved issue
    await expect(page.getByRole('button', { name: 'Approve Fix' })).toBeDisabled();
  });

  it('should execute action and refresh data', async () => {
    await page.getByRole('button', { name: 'Approve Fix' }).click();
    await page.getByRole('button', { name: 'Confirm' }).click();
    await expect(page.getByText('approved successfully')).toBeVisible();
    // Wait for modal to close and refresh
    await expect(page.getByText('Status: approved')).toBeVisible();
  });
});
```

### Manual Testing Checklist

- [ ] Button appears on Detail page for configured entity
- [ ] Button is hidden when user lacks permission
- [ ] Button is hidden when visibility condition fails
- [ ] Button is disabled when enabled condition fails
- [ ] Disabled tooltip shows on hover
- [ ] Confirmation modal displays correct message
- [ ] RPC executes with correct entity ID
- [ ] Success message displays (RPC override > metadata > default)
- [ ] Data refreshes after action (if configured)
- [ ] Navigation occurs after action (if configured)
- [ ] Error messages display for failed actions
- [ ] Loading spinner shows during execution
- [ ] Modal cannot be closed during execution

## Action Parameters (v0.32.0)

Entity actions can now accept user-provided parameters via form fields in the confirmation modal. This eliminates the need to navigate users to Edit pages for actions that need additional input.

### Architecture

**New Table**: `metadata.entity_action_params` (child of `entity_actions` via FK)

Each param row defines:
- `param_name` — RPC parameter name (e.g., `p_reason`)
- `display_name` — Label shown in modal form
- `param_type` — Input control type (see supported types below)
- `required` — Whether the field must be filled
- `sort_order` — Position in form
- `placeholder` / `default_value` — UI hints

**Type-specific columns**:
- `join_table` + `join_column` — Both required for `foreign_key` type (dropdown source), even when `options_source_rpc` is set
- `options_source_rpc` — For `foreign_key` type: custom RPC returning `[{id, display_name}]` (v0.54.0)
- `depends_on_params` — Sibling param names that trigger RPC re-fetch for cascading dropdowns (v0.54.0)
- `status_entity_type` — For `status` type (statuses discriminator)
- `category_entity_type` — For `category` type (categories discriminator, v0.41.1)
- `file_type` — For `file` type (`image`, `pdf`, `any`)
- `target_column` — For `photo_gallery` type: entity column name used to look up `photo_gallery_config` constraints (v0.55.0)

### Supported Parameter Types

| param_type | Input Control | Property Type Equivalent |
|-----------|--------------|--------------------------|
| `text` | `<textarea>` | TextLong |
| `text_short` | `<input type="text">` | TextShort |
| `number` | `<input type="number">` | IntegerNumber |
| `boolean` | DaisyUI checkbox | Boolean |
| `money` | Number with step=0.01 | Money |
| `date` | `<input type="date">` | Date |
| `datetime` | `<input type="datetime-local">` | DateTime (no TZ) |
| `datetime_local` | `<input type="datetime-local">` | DateTimeLocal (UTC) |
| `color` | `<input type="color">` | Color |
| `email` | `<input type="email">` | Email |
| `telephone` | `<input type="tel">` | Telephone |
| `status` | `<select>` from statuses | Status |
| `category` | `<select>` from categories | Category |
| `foreign_key` | `<select>` from join_table | ForeignKeyName |
| `user` | `<select>` from civic_os_users | User |
| `file` | File input (presigned URL) | File/FileImage/FilePDF |
| `geo_point` | Plain text input; no map picker yet | GeoPoint |
| `time_slot` | Plain text input; no range picker yet | TimeSlot |
| `photo_gallery` | PhotoGalleryEditor | PhotoGallery |

**Not supported** (different interaction model): ManyToMany, Payment, RecurringTimeSlot

**Note**: `photo_gallery` action param is a blank uploader — it does NOT pre-load the entity's existing gallery. The RPC decides how to handle the uploaded gallery (link, merge, replace).

**MAINTENANCE NOTE**: When adding a new `EntityPropertyType`, check if it should also be added as an action param type.

### Frontend Behavior

- Actions with `parameters.length > 0` **always** show the modal (even if `requires_confirmation = false`)
- A `FormGroup` is built dynamically from parameter definitions
- Dropdown options (`status`, `foreign_key`, `user`) are loaded on modal open
- FK params with `options_source_rpc` call the RPC instead of querying `join_table` (v0.54.0)
- Params with `depends_on_params` watch sibling FormControls; dependency changes trigger RPC re-fetch (300ms debounce)
- When all dependencies are null, the param's initial options load is skipped (watcher triggers first load)
- When a dependency is cleared, the dependent param's options are emptied and its selection is reset
- When a dependency changes and the current selection is no longer valid, it's automatically cleared
- Gallery params (`photo_gallery`) embed `PhotoGalleryEditorComponent` — always starts blank, draft created on first upload, `saveChanges()` called before RPC execution, gallery UUID passed as param value
- The Confirm button is disabled when: loading, form invalid, file uploading, **or gallery uploading**
- Form values are merged with `{ p_entity_id }` when calling the RPC
- An optional param left empty is omitted from the call, so its RPC argument needs a `DEFAULT`
- Modal size is `md` when params exist, `sm` when no params

### SQL Example

```sql
-- 1. RPC accepts additional params with DEFAULT NULL for backwards compat
CREATE OR REPLACE FUNCTION deny_time_off(
  p_entity_id BIGINT,
  p_response_notes TEXT DEFAULT NULL
)
RETURNS JSONB ...

-- 2. Define the param in metadata
INSERT INTO metadata.entity_action_params (
  entity_action_id, param_name, display_name, param_type,
  required, sort_order, placeholder
)
SELECT ea.id, 'p_response_notes', 'Reason for Denial', 'text',
       FALSE, 10, 'Optional: explain why this request was denied'
FROM metadata.entity_actions ea
WHERE ea.table_name = 'time_off_requests' AND ea.action_name = 'deny';
```

### View Embedding

The `schema_entity_actions` view embeds params as a `parameters` JSON array:
```json
{
  "id": 1,
  "action_name": "deny",
  "parameters": [
    {"param_name": "p_response_notes", "display_name": "Reason", "param_type": "text", "required": false, ...}
  ]
}
```

## Photo Gallery Action Params (v0.55.0)

Entity actions can include photo upload fields via the `photo_gallery` param type. This embeds the
`PhotoGalleryEditorComponent` (same component used on Edit pages) inside the action modal.

### Key Design Principle

Gallery params **always start blank**. Unlike Edit-page galleries that show existing images,
action param galleries create a fresh draft. The RPC receives the gallery UUID and decides
what to do — link it as-is, merge into an existing gallery, or replace.

### Architecture

New column on `metadata.entity_action_params`:

| Column | Type | Purpose |
|--------|------|---------|
| `target_column` | `NAME` | Entity column name — used to look up `photo_gallery_config` constraints |

**Constraints:**
- `photo_gallery` type requires `target_column`
- `target_column` is only allowed on `photo_gallery` type
- Multiple `photo_gallery` params on the same action are supported

### Frontend Flow

1. Modal opens → load `photo_gallery_config` for `target_column` (constraints only)
2. Gallery editor renders empty (no pre-loaded images)
3. User uploads photos → `GalleryService.createDraftGallery()` creates draft → thumbnails appear
4. User clicks Confirm → `PhotoGalleryEditorComponent.saveChanges()` persists uploads
5. Gallery UUID passed to RPC as the param value (or NULL if no photos uploaded)
6. RPC links/merges gallery as needed

### SQL Example

```sql
-- 1. RPC accepts gallery UUID param
CREATE OR REPLACE FUNCTION confirm_checkout(
    p_entity_id BIGINT,
    p_checkout_photos UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, metadata, pg_catalog
AS $$
BEGIN
    IF NOT has_permission('tool_reservation_checkouts', 'update') THEN
        RETURN jsonb_build_object('success', false, 'message', 'Permission denied');
    END IF;

    -- ... business logic ...

    -- Link gallery to entity if photos were uploaded
    IF p_checkout_photos IS NOT NULL THEN
        PERFORM link_gallery_to_entity(
            p_checkout_photos,
            'tool_reservation_checkouts',
            p_entity_id::TEXT,
            'checkout_photos'
        );
    END IF;

    RETURN jsonb_build_object('success', true, 'message', 'Checkout confirmed.', 'refresh', true);
END;
$$;

REVOKE EXECUTE ON FUNCTION confirm_checkout(BIGINT, UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION confirm_checkout(BIGINT, UUID) TO authenticated;

-- 2. Register the gallery param
INSERT INTO metadata.entity_action_params (
    entity_action_id, param_name, display_name, param_type,
    target_column, required, sort_order
)
SELECT ea.id, 'p_checkout_photos', 'Checkout Photos', 'photo_gallery',
       'checkout_photos', FALSE, 20
FROM metadata.entity_actions ea
WHERE ea.table_name = 'tool_reservation_checkouts'
  AND ea.action_name = 'confirm_checkout';
```

## Future Enhancements

### Phase 2: Bulk Actions

- Add `show_on_list` support
- Multi-select checkboxes on List page
- Pass array of IDs to RPC: `p_entity_ids BIGINT[]`
- Progress indicator for bulk operations
- Partial success handling (some succeed, some fail)

### ~~Phase 3: Parameters~~ ✅ Implemented (v0.32.0)

See "Action Parameters" section above.

### Phase 4: Advanced Conditions

- Support compound conditions (AND/OR)
- Reference related entity fields (e.g., `"field": "user.role"`)
- Computed conditions (call RPC to determine visibility)

### Phase 5: Workflow Integration

- Integrate with Status Type system
- Auto-generate actions from `metadata.status_transitions`
- Enforce workflow state machine
- Audit trail for action execution

## Related Documentation

- **RLS & Permissions**: `docs/AUTHENTICATION.md`
- **Metadata System**: `CLAUDE.md` sections on Property Types and Metadata Views
- **Testing Guidelines**: `docs/development/TESTING.md`
- **Status Type System**: `docs/development/STATUS_TYPE_SYSTEM.md`
- **PostgREST RPC Docs**: https://postgrest.org/en/stable/references/api/functions.html

## Questions & Decisions

**Q: Should we support actions without confirmation modals?**
A: Yes, set `requires_confirmation = false` to execute immediately on click. Use for low-risk actions like "Mark as Read".

**Q: Can one RPC be used for multiple actions?**
A: Yes, but generally better to have separate functions for clarity and permissions. Could pass `action_name` as parameter if needed.

**Q: How to handle long-running actions (e.g., generating reports)?**
A: Phase 2 - implement background jobs. RPC returns job ID, UI polls for completion. Show progress bar in modal.

**Q: Should actions support file uploads or complex inputs?**
A: Yes, through [Action Parameters](#action-parameters-v0320), including `file` and `photo_gallery` types. Use a separate page for longer forms.

**Q: Can actions create related records?**
A: Yes! RPC can INSERT into related tables. Consider returning new record ID in response.data and navigating to it.

## Feature Gaps Between Action Params and Property Types

Entity action parameters (`metadata.entity_action_params`) were introduced in v0.32.0 as a simpler subset of the property system. The gap has been partially closed:

| Feature | Properties | Action Params | Status |
|---------|-----------|---------------|--------|
| `options_source_rpc` | v0.44.0 | **v0.54.0** | ✅ Implemented |
| `depends_on_columns` / `depends_on_params` | v0.44.0 | **v0.54.0** | ✅ Implemented |
| `options_filter_column` | v0.53.0 | Missing | Medium — server-side computed column filter |
| `fk_search_modal` | v0.45.0 | Missing | Low — large option sets with search/pagination |

**RPC signature convention** (shared with properties):
```sql
CREATE FUNCTION get_filtered_options(p_id BIGINT, p_depends_on JSONB DEFAULT '{}')
RETURNS TABLE(id BIGINT, display_name TEXT)
```
- `p_id` = entity ID (the record being viewed on the Detail page)
- `p_depends_on` = JSONB with sibling param values (e.g., `{"p_tool_type_id": 5}`)
