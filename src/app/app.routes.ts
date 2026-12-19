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

import { Routes } from '@angular/router';
import { ListPage } from './pages/list/list.page';
import { DetailPage } from './pages/detail/detail.page';
import { CreatePage } from './pages/create/create.page';
import { EditPage } from './pages/edit/edit.page';
import { DashboardPage } from './pages/dashboard/dashboard.page';
import { schemaVersionGuard } from './guards/schema-version.guard';
import { authGuard } from './guards/auth.guard';
import { profileCompletionGuard } from './guards/profile-completion.guard';
import { entityResolver } from './sdk/entity-resolver';

export const routes: Routes = [
    // Auth action routes — no guards (login/logout must work for unauthenticated users)
    {
        path: 'login',
        loadComponent: () => import('./pages/auth-action/auth-action.page')
            .then(m => m.AuthActionPage),
        data: { mode: 'login' }
    },
    {
        path: 'logout',
        loadComponent: () => import('./pages/auth-action/auth-action.page')
            .then(m => m.AuthActionPage),
        data: { mode: 'logout' }
    },
    // Profile page sits outside the completion guard wrapper (prevents redirect loop)
    {
        path: 'profile',
        loadComponent: () => import('./pages/profile/profile.page')
            .then(m => m.ProfilePage),
        canActivate: [schemaVersionGuard, authGuard],
        data: { titleKey: 'profile.my_profile' }
    },
    {
        path: 'profile/:userId',
        loadComponent: () => import('./pages/profile/profile.page')
            .then(m => m.ProfilePage),
        canActivate: [schemaVersionGuard, authGuard],
        data: { titleKey: 'profile.my_profile' }
    },
    // Record invitation links (v0.96.0). Outside the completion guard: an
    // invitee may be signing in to create the very record a required profile
    // extension asks for. Signed-out visitors are offered sign-in here.
    {
        path: 'invite/:token',
        loadComponent: () => import('./pages/invite/invite.page')
            .then(m => m.InvitePage),
        canActivate: [schemaVersionGuard],
        data: { titleKey: 'invite.title' }
    },
    // All other routes wrapped with profileCompletionGuard via canActivateChild
    {
        path: '',
        canActivateChild: [profileCompletionGuard],
        children: [
            {
                path: '',
                component: DashboardPage,
                canActivate: [schemaVersionGuard],
                data: { titleKey: 'nav.home' }
            },
            {
                path: 'dashboard/:id',
                component: DashboardPage,
                canActivate: [schemaVersionGuard],
                data: { titleKey: 'nav.home' }
            },
            {
                path: 'schema-editor',
                loadComponent: () => import('./pages/schema-editor/schema-editor.page')
                    .then(m => m.SchemaEditorPage),
                canActivate: [schemaVersionGuard],
                data: { titleKey: 'sidebar.database_schema' }
            },
            {
                path: 'system/functions',
                loadComponent: () => import('./pages/system-functions/system-functions.page')
                    .then(m => m.SystemFunctionsPage),
                canActivate: [schemaVersionGuard, authGuard],
                data: { titleKey: 'sidebar.functions' }
            },
            {
                path: 'system/entity-code/:tableName',
                loadComponent: () => import('./pages/entity-code/entity-code.page')
                    .then(m => m.EntityCodePage),
                canActivate: [schemaVersionGuard, authGuard],
                data: { titleKey: 'title.entity_code' }
            },
            {
                path: 'system/policies',
                loadComponent: () => import('./pages/system-policies/system-policies.page')
                    .then(m => m.SystemPoliciesPage),
                canActivate: [schemaVersionGuard, authGuard],
                data: { titleKey: 'sidebar.policies' }
            },
            {
                path: 'permissions',
                loadComponent: () => import('./pages/permissions/permissions.page')
                    .then(m => m.PermissionsPage),
                canActivate: [schemaVersionGuard, authGuard],
                data: { titleKey: 'sidebar.permissions' }
            },
            {
                path: 'entity-management',
                loadComponent: () => import('./pages/entity-management/entity-management.page')
                    .then(m => m.EntityManagementPage),
                canActivate: [schemaVersionGuard, authGuard],
                data: { titleKey: 'sidebar.entities' }
            },
            {
                path: 'property-management',
                loadComponent: () => import('./pages/property-management/property-management.page')
                    .then(m => m.PropertyManagementPage),
                canActivate: [schemaVersionGuard, authGuard],
                data: { titleKey: 'sidebar.properties' }
            },
            {
                path: 'notifications/templates',
                loadComponent: () => import('./pages/template-management/template-management.page')
                    .then(m => m.TemplateManagementPage),
                canActivate: [schemaVersionGuard, authGuard],
                data: { titleKey: 'sidebar.notifications' }
            },
            {
                path: 'admin/payments',
                loadComponent: () => import('./pages/admin-payments/admin-payments.page')
                    .then(m => m.AdminPaymentsPage),
                canActivate: [schemaVersionGuard, authGuard],
                data: { titleKey: 'sidebar.payments' }
            },
            {
                path: 'admin/users',
                loadComponent: () => import('./pages/user-management/user-management.page')
                    .then(m => m.UserManagementPage),
                canActivate: [schemaVersionGuard, authGuard],
                data: { titleKey: 'sidebar.users' }
            },
            {
                path: 'admin/static-assets',
                loadComponent: () => import('./pages/static-assets/static-assets.page')
                    .then(m => m.StaticAssetsPage),
                canActivate: [schemaVersionGuard, authGuard],
                data: { titleKey: 'sidebar.static_assets' }
            },
            {
                path: 'admin/files',
                loadComponent: () => import('./pages/admin-files/admin-files.page')
                    .then(m => m.AdminFilesPage),
                canActivate: [schemaVersionGuard, authGuard],
                data: { titleKey: 'sidebar.files' }
            },
            {
                path: 'admin/statuses',
                loadComponent: () => import('./pages/admin-statuses/admin-statuses.page')
                    .then(m => m.AdminStatusesPage),
                canActivate: [schemaVersionGuard, authGuard],
                data: { titleKey: 'sidebar.statuses' }
            },
            {
                path: 'admin/config',
                loadComponent: () => import('./pages/admin-config/admin-config.page')
                    .then(m => m.AdminConfigPage),
                canActivate: [schemaVersionGuard, authGuard],
                data: { titleKey: 'sidebar.config' }
            },
            {
                path: 'admin/menu',
                loadComponent: () => import('./pages/admin-menu/admin-menu.page')
                    .then(m => m.AdminMenuPage),
                canActivate: [schemaVersionGuard, authGuard],
                data: { titleKey: 'sidebar.menu' }
            },
            {
                path: 'admin/categories',
                loadComponent: () => import('./pages/admin-categories/admin-categories.page')
                    .then(m => m.AdminCategoriesPage),
                canActivate: [schemaVersionGuard, authGuard],
                data: { titleKey: 'sidebar.categories' }
            },
            {
                path: 'admin/translations',
                loadComponent: () => import('./pages/admin-translations/admin-translations.page')
                    .then(m => m.AdminTranslationsPage),
                canActivate: [schemaVersionGuard, authGuard],
                data: { titleKey: 'sidebar.translations' }
            },
            {
                path: 'admin/galleries',
                loadComponent: () => import('./pages/admin-galleries/admin-galleries.page')
                    .then(m => m.AdminGalleriesPage),
                canActivate: [schemaVersionGuard, authGuard],
                data: { titleKey: 'sidebar.galleries' }
            },
            {
                path: 'admin/recurring-schedules',
                loadComponent: () => import('./pages/series-group-management/series-group-management.page')
                    .then(m => m.SeriesGroupManagementPage),
                canActivate: [schemaVersionGuard, authGuard],
                data: { titleKey: 'sidebar.recurring_schedules' }
            },
            {
                path: 'admin/recurring-schedules/:groupId',
                loadComponent: () => import('./pages/series-group-management/series-group-management.page')
                    .then(m => m.SeriesGroupManagementPage),
                canActivate: [schemaVersionGuard, authGuard],
                data: { titleKey: 'sidebar.recurring_schedules' }
            },
            {
                path: 'view/:entityKey',
                component: ListPage,
                canActivate: [schemaVersionGuard],
                resolve: { entityHandle: entityResolver }
            },
            {
                path: 'view/:entityKey/:entityId',
                component: DetailPage,
                canActivate: [schemaVersionGuard],
                resolve: { entityHandle: entityResolver }
            },
            {
                path: 'create/:entityKey',
                component: CreatePage,
                canActivate: [schemaVersionGuard, authGuard],
                resolve: { entityHandle: entityResolver }
            },
            {
                path: 'edit/:entityKey/:entityId',
                component: EditPage,
                canActivate: [schemaVersionGuard, authGuard],
                resolve: { entityHandle: entityResolver }
            },
        ]
    },
];
