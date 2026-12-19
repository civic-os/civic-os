/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU Affero General Public License as published
 * by the Free Software Foundation, either version 3 of the License, or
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

import { Component, inject, signal, computed, ChangeDetectionStrategy } from '@angular/core';
import { toSignal } from '@angular/core/rxjs-interop';

import { FormsModule } from '@angular/forms';

import { PermissionsService, Role, RolePermission, EntityActionPermission, RoleDelegation } from '../../services/permissions.service';
import { AuthService } from '../../services/auth.service';
import { forkJoin, of, switchMap, map, catchError, BehaviorSubject, take, tap, shareReplay } from 'rxjs';
import { CosModalComponent } from '../../components/cos-modal/cos-modal.component';
import { TranslatePipe } from '../../pipes/translate.pipe';
import { ContrastTextDirective } from '../../directives/contrast-text.directive';

type PermissionTab = 'tables' | 'actions' | 'delegation';

interface PermissionMatrix {
  tableName: string;
  create: boolean;
  read: boolean;
  update: boolean;
  delete: boolean;
}

interface PermissionsData {
  roles: Role[];
  permissionMatrix: PermissionMatrix[];
  loading: boolean;
  error?: string;
}

@Component({
  selector: 'app-permissions',
  changeDetection: ChangeDetectionStrategy.OnPush,
  imports: [FormsModule, CosModalComponent, TranslatePipe, ContrastTextDirective],
  templateUrl: './permissions.page.html',
  styleUrl: './permissions.page.css'
})
export class PermissionsPage {
  private permissionsService = inject(PermissionsService);
  public auth = inject(AuthService);

  permissionTypes = ['create', 'read', 'update', 'delete'];

  // Tab state
  activeTab = signal<PermissionTab>('tables');

  /**
   * Determines which permission types are applicable for a given table/entity name.
   * Virtual permissions (containing ':') have restricted permission sets.
   *
   * Examples:
   * - 'issues' → ['create', 'read', 'update', 'delete'] (full CRUD)
   * - 'reservations:notes' → ['create', 'read'] (notes only need read/create)
   * - 'payments:refund' → future action permission example
   *
   * @param tableName Table or virtual entity name
   * @returns Array of applicable permission types
   */
  getApplicablePermissions(tableName: string): string[] {
    // Check for virtual permissions (contain ':')
    if (tableName.includes(':')) {
      const suffix = tableName.split(':').pop();

      // Notes only need read and create (update/delete handled by RLS at author level)
      if (suffix === 'notes') {
        return ['create', 'read'];
      }

      // Future: Add other virtual permission patterns here
      // e.g., 'payments:refund' → ['create'] (just the action)

      // Default for unknown virtual permissions: just the permission that exists
      return ['create', 'read'];
    }

    // Regular tables get full CRUD
    return this.permissionTypes;
  }

  /**
   * Check if a permission type is applicable for a given table.
   * Used in template to conditionally show/hide checkboxes.
   */
  isPermissionApplicable(tableName: string, permissionType: string): boolean {
    return this.getApplicablePermissions(tableName).includes(permissionType);
  }

  // Modal state for creating roles
  showCreateModal = signal(false);
  newRoleDisplayName = signal('');
  newRoleDescription = signal('');
  createLoading = signal(false);
  createError = signal<string | undefined>(undefined);
  successMessage = signal<string | undefined>(undefined);
  newlyCreatedRoleName = signal<string | undefined>(undefined);

  /** Preview the role_key that will be auto-generated from the display name */
  computeRoleKey(displayName: string): string {
    return displayName.trim().replace(/[^a-zA-Z0-9]+/g, '_').toLowerCase();
  }

  /** Computed preview of role_key for the create modal */
  newRoleKeyPreview = computed(() => this.computeRoleKey(this.newRoleDisplayName()));

  // Roles: writable signal updated by initial load and create/delete handlers. Declared before
  // `data`, whose initializer writes it (synchronously when the source is synchronous).
  roles = signal<Role[]>([]);

  // One rpc/is_admin call per page load, shared by the gate below and the data load. A failed
  // call reaches `data` as an error, so the page says the check failed rather than that the
  // user is not an admin.
  private adminCheck$ = this.permissionsService.isAdmin().pipe(shareReplay(1));

  isAdmin = toSignal(
    this.adminCheck$.pipe(
      catchError(() => of(false))
    ),
    { initialValue: false }
  );

  // Track selected role ID (user input)
  selectedRoleId = signal<number | undefined>(undefined);

  // Create a subject to trigger permission reloads
  private selectedRoleIdSubject = new BehaviorSubject<number | undefined>(undefined);

  // Load all data reactively
  private data = toSignal(
    this.adminCheck$.pipe(
      switchMap(isAdmin => {
        if (!isAdmin) {
          return of({
            roles: [],
            permissionMatrix: [],
            loading: false,
            error: 'Admin access required'
          } as PermissionsData);
        }

        // Load roles first
        return this.permissionsService.getRoles().pipe(
          tap(roles => this.roles.set(roles)),
          switchMap(roles => {
            if (roles.length === 0) {
              return of({
                roles: [],
                permissionMatrix: [],
                loading: false
              } as PermissionsData);
            }

            // Auto-select first role
            const firstRoleId = roles[0].id;
            this.selectedRoleId.set(firstRoleId);
            this.selectedRoleIdSubject.next(firstRoleId);

            // Load permissions for selected role
            return this.selectedRoleIdSubject.pipe(
              switchMap(roleId => {
                if (roleId === undefined) {
                  return of({ roles, permissionMatrix: [], loading: false } as PermissionsData);
                }

                return forkJoin({
                  tables: this.permissionsService.getTables().pipe(take(1)),
                  permissions: this.permissionsService.getRolePermissions(roleId).pipe(take(1))
                }).pipe(
                  map(({ tables, permissions }) => {
                    const matrix = this.buildPermissionMatrix(tables, permissions);
                    return {
                      roles,
                      permissionMatrix: matrix,
                      loading: false
                    } as PermissionsData;
                  }),
                  catchError(() => of({
                    roles,
                    permissionMatrix: [],
                    loading: false,
                    error: 'Failed to load permissions'
                  } as PermissionsData))
                );
              })
            );
          }),
          catchError(() => of({
            roles: [],
            permissionMatrix: [],
            loading: false,
            error: 'Failed to load roles'
          } as PermissionsData))
        );
      }),
      catchError(() => of({
        roles: [],
        permissionMatrix: [],
        loading: false,
        error: 'Failed to verify admin access'
      } as PermissionsData))
    ),
    { initialValue: { roles: [], permissionMatrix: [], loading: true } as PermissionsData }
  );

  permissionMatrix = computed(() => this.data()?.permissionMatrix || []);
  loading = computed(() => this.data()?.loading ?? true);
  error = computed(() => this.data()?.error);

  onRoleChange(newRoleId: number) {
    this.selectedRoleId.set(newRoleId);
    this.selectedRoleIdSubject.next(newRoleId);

    // Reload tab-specific data
    if (this.activeTab() === 'actions') {
      this.loadEntityActionPermissions();
    } else if (this.activeTab() === 'delegation') {
      this.loadDelegationMatrix();
    }
  }

  private buildPermissionMatrix(tables: string[], permissions: RolePermission[]): PermissionMatrix[] {
    // Get unique table names from permissions that may not be in schema entities
    // (e.g., payment_transactions, payment_refunds are views with permissions)
    const permissionTableNames = [...new Set(permissions.map(p => p.table_name))];

    // Merge schema entities with permission tables, removing duplicates
    const allTables = [...new Set([...tables, ...permissionTableNames])].sort();

    return allTables.map(tableName => {
      const tablePerms = permissions.filter(p => p.table_name === tableName);
      return {
        tableName,
        create: tablePerms.find(p => p.permission_type === 'create')?.has_permission || false,
        read: tablePerms.find(p => p.permission_type === 'read')?.has_permission || false,
        update: tablePerms.find(p => p.permission_type === 'update')?.has_permission || false,
        delete: tablePerms.find(p => p.permission_type === 'delete')?.has_permission || false
      };
    });
  }

  /** A revoke from the `user` role that admin would also lose, awaiting confirmation. */
  pendingRevoke = signal<{ roleId: number; tableName: string; permission: string } | undefined>(undefined);

  /** Set when a permission update fails, so the operator sees it instead of a dead click. */
  permissionError = signal<string | undefined>(undefined);

  /**
   * Toggle a permission for the selected role. Admin never inherits from `user`, so revoking a
   * permission from `user` that admin does not hold directly also removes it from admins. Warn
   * and ask for confirmation first (issue #50).
   *
   * @param event Optional change event; on a deferred revoke the checkbox is put back until confirmed.
   */
  togglePermission(tableName: string, permission: string, currentValue: boolean, event?: Event) {
    const roleId = this.selectedRoleId();
    if (roleId === undefined) return;

    const newValue = !currentValue;
    const selectedRole = this.roles().find(r => r.id === roleId);
    const adminRole = this.roles().find(r => r.role_key === 'admin');

    if (!newValue && selectedRole?.role_key === 'user' && adminRole) {
      if (event?.target instanceof HTMLInputElement) {
        event.target.checked = currentValue;
      }
      this.permissionError.set(undefined);
      this.permissionsService.getRolePermissions(adminRole.id).pipe(take(1)).subscribe({
        next: adminPerms => {
          const adminHolds = adminPerms.some(p =>
            p.table_name === tableName && p.permission_type === permission && p.has_permission);
          if (adminHolds) {
            this.applyPermission(roleId, tableName, permission, false);
          } else {
            this.pendingRevoke.set({ roleId, tableName, permission });
          }
        },
        // Fail closed: warn and let the operator decide, as an empty admin list would
        error: () => this.pendingRevoke.set({ roleId, tableName, permission })
      });
      return;
    }

    this.applyPermission(roleId, tableName, permission, newValue);
  }

  confirmRevoke() {
    const pending = this.pendingRevoke();
    this.pendingRevoke.set(undefined);
    if (pending) {
      this.applyPermission(pending.roleId, pending.tableName, pending.permission, false);
    }
  }

  cancelRevoke() {
    this.pendingRevoke.set(undefined);
  }

  dismissPermissionError() {
    this.permissionError.set(undefined);
  }

  private applyPermission(roleId: number, tableName: string, permission: string, newValue: boolean) {
    this.permissionError.set(undefined);
    this.permissionsService.setRolePermission(
      roleId,
      tableName,
      permission,
      newValue
    ).subscribe({
      next: (response) => {
        if (!response.success) {
          console.error('Failed to update permission:', response.error);
          this.permissionError.set(response.error?.humanMessage || 'permissions.update_failed');
        }
        // Reload either way so the checkbox reflects server state
        this.selectedRoleIdSubject.next(roleId);
      },
      error: (err) => {
        console.error('Failed to update permission:', err);
        this.permissionError.set('permissions.update_failed');
        this.selectedRoleIdSubject.next(roleId);
      }
    });
  }

  openCreateRoleModal() {
    // Reset form state
    this.newRoleDisplayName.set('');
    this.newRoleDescription.set('');
    this.createError.set(undefined);
    this.successMessage.set(undefined);
    this.newlyCreatedRoleName.set(undefined);
    this.showCreateModal.set(true);
  }

  closeCreateRoleModal() {
    this.showCreateModal.set(false);
  }

  validateDisplayName(name: string): string | undefined {
    if (!name || name.trim() === '') {
      return 'Display name is required';
    }
    return undefined;
  }

  submitCreateRole() {
    const displayName = this.newRoleDisplayName().trim();
    const description = this.newRoleDescription().trim();

    // Validate
    const validationError = this.validateDisplayName(displayName);
    if (validationError) {
      this.createError.set(validationError);
      return;
    }

    // Clear errors and start loading
    this.createError.set(undefined);
    this.createLoading.set(true);

    this.permissionsService.createRole(displayName, description || undefined).subscribe({
      next: (response) => {
        this.createLoading.set(false);
        if (response.success && response.roleId) {
          // Success! Close modal and show success message
          this.showCreateModal.set(false);
          this.successMessage.set(`Role '${displayName}' created successfully!`);
          this.newlyCreatedRoleName.set(displayName);

          // Reload roles and auto-select the new role
          this.permissionsService.getRoles().subscribe({
            next: (roles) => {
              this.roles.set(roles);
              const newRole = roles.find(r => r.id === response.roleId);
              if (newRole) {
                this.selectedRoleId.set(newRole.id);
                this.selectedRoleIdSubject.next(newRole.id);
              }
            }
          });
        } else {
          this.createError.set(response.error?.humanMessage || 'Failed to create role');
        }
      },
      error: (err) => {
        this.createLoading.set(false);
        this.createError.set('Failed to create role. Please try again.');
      }
    });
  }

  dismissSuccess() {
    this.successMessage.set(undefined);
    this.newlyCreatedRoleName.set(undefined);
  }

  // =========================================================================
  // ENTITY ACTION PERMISSIONS (v0.18.1)
  // =========================================================================

  // Entity action permissions state
  entityActionPermissions = signal<EntityActionPermission[]>([]);
  entityActionLoading = signal(false);

  /**
   * Load entity action permissions for the selected role.
   * Called when switching to the Actions tab or when role changes.
   */
  loadEntityActionPermissions() {
    const roleId = this.selectedRoleId();
    if (roleId === undefined) return;

    this.entityActionLoading.set(true);

    // Load actions and role grants in parallel
    forkJoin({
      actions: this.permissionsService.getEntityActionPermissions(roleId).pipe(take(1)),
      grants: this.permissionsService.getEntityActionRoles(roleId).pipe(take(1))
    }).subscribe({
      next: ({ actions, grants }) => {
        // Merge grant status into actions
        const withPermissions = actions.map(action => ({
          ...action,
          has_permission: grants.includes(action.id)
        }));
        this.entityActionPermissions.set(withPermissions);
        this.entityActionLoading.set(false);
      },
      error: () => {
        this.entityActionLoading.set(false);
      }
    });
  }

  private readonly TAB_ORDER: PermissionTab[] = ['tables', 'actions', 'delegation'];

  /**
   * Handle arrow-key navigation within the tablist (WCAG 2.1.1).
   * Left/Right arrows move focus to adjacent tabs and activate them.
   */
  onTablistKeydown(event: KeyboardEvent): void {
    const currentIndex = this.TAB_ORDER.indexOf(this.activeTab());
    let nextIndex: number;

    if (event.key === 'ArrowRight') {
      nextIndex = (currentIndex + 1) % this.TAB_ORDER.length;
    } else if (event.key === 'ArrowLeft') {
      nextIndex = (currentIndex - 1 + this.TAB_ORDER.length) % this.TAB_ORDER.length;
    } else {
      return;
    }

    event.preventDefault();
    const nextTab = this.TAB_ORDER[nextIndex];
    this.switchTab(nextTab);

    // Move DOM focus to the newly active tab button
    const tablist = (event.currentTarget as HTMLElement).closest('[role="tablist"]');
    const tabButtons = tablist?.querySelectorAll<HTMLButtonElement>('[role="tab"]');
    tabButtons?.[nextIndex]?.focus();
  }

  /**
   * Switch to a tab. Loads entity actions or delegation data as needed.
   */
  switchTab(tab: PermissionTab) {
    this.activeTab.set(tab);
    if (tab === 'actions') {
      this.loadEntityActionPermissions();
    } else if (tab === 'delegation') {
      this.loadDelegationMatrix();
    }
  }

  /**
   * Toggle entity action permission for current role.
   */
  toggleEntityActionPermission(action: EntityActionPermission) {
    const roleId = this.selectedRoleId();
    if (roleId === undefined) return;

    const newValue = !action.has_permission;

    this.permissionsService.setEntityActionPermission(action.id, roleId, newValue).subscribe({
      next: (response) => {
        if (response.success) {
          // Update local state optimistically
          this.entityActionPermissions.update(actions =>
            actions.map(a =>
              a.id === action.id ? { ...a, has_permission: newValue } : a
            )
          );
        } else {
          console.error('Failed to update entity action permission:', response.error);
        }
      },
      error: (err) => {
        console.error('Failed to update entity action permission:', err);
      }
    });
  }

  // =========================================================================
  // ROLE DELEGATION (v0.31.0)
  // =========================================================================

  delegationLoading = signal(false);
  delegationManagedIds = signal<Set<number>>(new Set());

  /**
   * Roles eligible for delegation: not 'anonymous' (framework-only permission role) and not derived
   * roles (v0.101.0), which profile records give and nobody assigns.
   */
  delegationRoles = computed(() => this.roles().filter(r => r.role_key !== 'anonymous' && !r.is_derived));

  /** The selected role, to mark a derived one next to the selector. */
  selectedRole = computed(() => this.roles().find(r => r.id === this.selectedRoleId()));

  // Delete role state
  showDeleteModal = signal(false);
  deleteLoading = signal(false);

  loadDelegationMatrix() {
    const roleId = this.selectedRoleId();
    if (roleId === undefined) return;

    this.delegationLoading.set(true);

    this.permissionsService.getRoleCanManage(roleId).pipe(take(1)).subscribe({
      next: (delegations) => {
        this.delegationManagedIds.set(new Set(delegations.map(d => d.managed_role_id)));
        this.delegationLoading.set(false);
      },
      error: () => {
        this.delegationLoading.set(false);
      }
    });
  }

  isDelegated(managedRoleId: number): boolean {
    return this.delegationManagedIds().has(managedRoleId);
  }

  toggleDelegation(managedRoleId: number) {
    const managerRoleId = this.selectedRoleId();
    if (managerRoleId === undefined) return;

    const currentlyEnabled = this.isDelegated(managedRoleId);
    const newValue = !currentlyEnabled;

    this.permissionsService.setRoleCanManage(managerRoleId, managedRoleId, newValue).subscribe({
      next: (response) => {
        if (response.success) {
          this.delegationManagedIds.update(ids => {
            const updated = new Set(ids);
            if (newValue) {
              updated.add(managedRoleId);
            } else {
              updated.delete(managedRoleId);
            }
            return updated;
          });
        } else {
          console.error('Failed to update delegation:', response.error);
        }
      },
      error: (err) => {
        console.error('Failed to update delegation:', err);
      }
    });
  }

  openDeleteRoleModal() {
    this.showDeleteModal.set(true);
  }

  closeDeleteRoleModal() {
    this.showDeleteModal.set(false);
  }

  submitDeleteRole() {
    const roleId = this.selectedRoleId();
    if (roleId === undefined) return;

    const roleName = this.roles().find(r => r.id === roleId)?.display_name;

    this.deleteLoading.set(true);

    this.permissionsService.deleteRole(roleId).subscribe({
      next: (response) => {
        this.deleteLoading.set(false);
        if (response.success) {
          this.showDeleteModal.set(false);
          const affectedUsers = response.body?.affected_users ?? 0;
          const affectedMsg = affectedUsers > 0 ? ` (${affectedUsers} user${affectedUsers === 1 ? '' : 's'} unassigned)` : '';
          this.successMessage.set(`Role '${roleName}' deleted successfully.${affectedMsg}`);
          this.newlyCreatedRoleName.set(undefined);
          // Reload roles — select first available
          this.permissionsService.getRoles().subscribe({
            next: (roles) => {
              this.roles.set(roles);
              if (roles.length > 0) {
                this.selectedRoleId.set(roles[0].id);
                this.selectedRoleIdSubject.next(roles[0].id);
                // Reload tab-specific data for new selected role
                if (this.activeTab() === 'delegation') {
                  this.loadDelegationMatrix();
                } else if (this.activeTab() === 'actions') {
                  this.loadEntityActionPermissions();
                }
              }
            }
          });
        } else {
          this.showDeleteModal.set(false);
          this.successMessage.set(undefined);
          // Use the error signal from the parent scope
          console.error('Failed to delete role:', response.error);
        }
      },
      error: () => {
        this.deleteLoading.set(false);
      }
    });
  }
}
