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

import { ComponentFixture, TestBed } from '@angular/core/testing';
import { computed, provideZonelessChangeDetection, signal, WritableSignal } from '@angular/core';
import { provideRouter } from '@angular/router';
import { Observable, map, of, throwError } from 'rxjs';
import type { MenuNodeRow } from '@civic-os/core';
import { provideTranslationTesting } from '../../testing/translation-testing';
import { AdminMenuPage } from './admin-menu.page';
import { MenuAdminService, MenuDashboard, MenuRole, SaveMenuResult } from '../../services/menu-admin.service';
import { SchemaService } from '../../services/schema.service';
import { AuthService } from '../../services/auth.service';
import { SchemaEntityTable } from '../../interfaces/entity';

const node = (key: string, over: Partial<MenuNodeRow> = {}): MenuNodeRow => ({
  node_key: key, node_kind: 'entity', target_key: key, display_name: null, icon: null,
  parent_node_key: null, sort_order: 0, is_hidden: false, collapsed_by_default: false,
  dashboard_id: null, dashboard_display_name: null, visible_to_roles: null, ...over,
});

const entity = (table: string, over: Partial<SchemaEntityTable> = {}): SchemaEntityTable =>
  ({ table_name: table, display_name: table.charAt(0).toUpperCase() + table.slice(1), sort_order: 0, is_view: false, ...over } as SchemaEntityTable);

const NODES: MenuNodeRow[] = [
  node('issues', { sort_order: 0 }),
  node('intake', { node_kind: 'heading', target_key: null, display_name: 'Intake', sort_order: 10 }),
  node('referrals', { parent_node_key: 'intake', sort_order: 0 }),
];
const ENTITIES = [entity('issues'), entity('referrals'), entity('reports', { is_view: true }), entity('notes')];
const DASHBOARDS: MenuDashboard[] = [
  { id: 1, display_name: 'Overview', show_in_selector: true },
  { id: 2, display_name: 'Staff', show_in_selector: false },
];
const ROLES: MenuRole[] = [
  { role_key: 'user', display_name: 'User', is_derived: false, dashboard_ids: [1] },
  { role_key: 'editor', display_name: 'Editor', is_derived: false, dashboard_ids: [1] },
  { role_key: 'manager', display_name: 'Manager', is_derived: false, dashboard_ids: [1, 2] },
  { role_key: 'admin', display_name: 'Administrator', is_derived: false, dashboard_ids: [1, 2] },
];

describe('AdminMenuPage', () => {
  let fixture: ComponentFixture<AdminMenuPage>;
  let component: AdminMenuPage;
  let el: HTMLElement;
  let getNodes: ReturnType<typeof vi.fn>;
  let saveTree: ReturnType<typeof vi.fn>;
  let refreshMenuCache: ReturnType<typeof vi.fn>;
  let getDashboards: ReturnType<typeof vi.fn>;
  let getRoles: ReturnType<typeof vi.fn>;
  let permissionsLoaded: WritableSignal<boolean>;

  /** getNodes' reply: the nodes at a menu version. */
  const snapshot = (nodes: Observable<MenuNodeRow[]>, version = 'v1') => nodes.pipe(map(n => ({ nodes: n, version })));

  async function create(options: {
    admin?: boolean; permissions?: string[]; loaded?: boolean; nodes?: Observable<MenuNodeRow[]>; dashboards?: MenuDashboard[];
    roles?: Observable<MenuRole[]>;
  } = {}) {
    permissionsLoaded = signal(options.loaded ?? true);
    getDashboards = vi.fn().mockReturnValue(of(options.dashboards ?? DASHBOARDS));
    getRoles = vi.fn().mockReturnValue(options.roles ?? of(ROLES));
    getNodes = vi.fn().mockReturnValue(snapshot(options.nodes ?? of(NODES)));
    saveTree = vi.fn().mockReturnValue(of<SaveMenuResult>({ success: true }));
    refreshMenuCache = vi.fn();
    await TestBed.configureTestingModule({
      imports: [AdminMenuPage],
      providers: [
        provideTranslationTesting(),
        provideZonelessChangeDetection(),
        provideRouter([]),
        { provide: MenuAdminService, useValue: { getNodes, saveTree, getDashboards, getRoles } },
        { provide: SchemaService, useValue: { getEntitiesForManagement: () => of(ENTITIES), refreshMenuCache } },
        {
          provide: AuthService,
          useValue: {
            isAdmin: () => options.admin ?? true,
            permissionsLoaded,
            hasPermission: (table: string, permission: string) => (options.permissions ?? []).includes(`${table}:${permission}`),
            permission: (table: string, permission: string) =>
              computed(() => permissionsLoaded() && (options.permissions ?? []).includes(`${table}:${permission}`))
          }
        },
      ]
    }).compileComponents();
    fixture = TestBed.createComponent(AdminMenuPage);
    component = fixture.componentInstance;
    el = fixture.nativeElement;
    fixture.detectChanges();
    await fixture.whenStable();
    fixture.detectChanges();
  }

  const rowEl = (key: string) => el.querySelector(`[data-row-key="${key}"]`) as HTMLElement;
  const button = (key: string, action: string) => rowEl(key).querySelector(`[data-action="${action}"]`) as HTMLButtonElement;
  const saveButton = () => el.querySelector('[data-testid="menu-save"]') as HTMLButtonElement;
  const discardButton = () => el.querySelector('[data-testid="menu-discard"]') as HTMLButtonElement;
  const draft = () => component.rows().map(r => `${r.depth}:${r.key}`);

  function typeInto(input: HTMLInputElement, text: string) {
    input.value = text;
    input.dispatchEvent(new Event('input'));
    fixture.detectChanges();
  }

  async function flush() {
    fixture.detectChanges();
    await fixture.whenStable();
  }

  describe('admin', () => {
    beforeEach(() => create());

    it('loads the nodes as a draft in display order', () => {
      expect(draft()).toEqual(['1:issues', '1:intake', '2:referrals']);
      expect(getNodes).toHaveBeenCalledTimes(1);
      expect(el.querySelector('[data-row-key="intake"]')).toBeTruthy();
    });

    it('lists unplaced entities, marking tables and views', () => {
      const tray = el.querySelector('[data-testid="menu-unplaced"]')!;
      expect(tray.querySelector('[data-unplaced-key="reports"]')!.textContent).toContain('View');
      expect(tray.querySelector('[data-unplaced-key="notes"]')!.textContent).toContain('Table');
      expect(tray.querySelector('[data-unplaced-key="issues"]')).toBeNull();
    });

    it('starts clean: Save and Discard are disabled', () => {
      expect(saveButton().disabled).toBe(true);
      expect(discardButton().disabled).toBe(true);
    });

    it('adds an unplaced entity at the root, last', async () => {
      (el.querySelector('[data-unplaced-key="notes"] button') as HTMLButtonElement).click();
      await flush();
      expect(draft()).toEqual(['1:issues', '1:intake', '2:referrals', '1:notes']);
      expect(el.querySelector('[data-unplaced-key="notes"]')).toBeNull();
      expect(saveButton().disabled).toBe(false);
    });

    it('adds a heading with a slug key, de-duplicated against existing keys', async () => {
      const input = el.querySelector('#menu-new-heading') as HTMLInputElement;
      typeInto(input, 'Intake');
      (input.form as HTMLFormElement).dispatchEvent(new Event('submit'));
      await flush();
      expect(draft()).toContain('1:intake_2');
      expect(component.rows().find(r => r.key === 'intake_2')!.label).toBe('Intake');
      expect(input.value).toBe('');
    });

    it('keeps the Add button submittable but marked disabled while the label is blank', async () => {
      const input = el.querySelector('#menu-new-heading') as HTMLInputElement;
      const add = input.form!.querySelector('button[type="submit"]') as HTMLButtonElement;
      // Never the disabled attribute: implicit submission (Enter) would be lost before the next render
      expect(add.disabled).toBe(false);
      expect(add.getAttribute('aria-disabled')).toBe('true');
      (input.form as HTMLFormElement).dispatchEvent(new Event('submit'));
      await flush();
      expect(draft()).toEqual(['1:issues', '1:intake', '2:referrals']);
      typeInto(input, 'Intake');
      expect(add.getAttribute('aria-disabled')).toBeNull();
      expect(add.classList.contains('btn-disabled')).toBe(false);
    });

    it('slugs an unusable heading label to "heading"', async () => {
      component.newHeadingLabel.set('???');
      component.addHeading();
      expect(draft()).toContain('1:heading');
    });

    it('ignores a blank heading label', () => {
      component.newHeadingLabel.set('   ');
      component.addHeading();
      expect(draft()).toEqual(['1:issues', '1:intake', '2:referrals']);
    });

    it('moves a row and announces its place', async () => {
      button('issues', 'down').click();
      await flush();
      expect(draft()).toEqual(['1:intake', '2:referrals', '1:issues']);
      expect(el.querySelector('[data-testid="menu-announcement"]')!.textContent)
        .toBe('Issues moved to the top level, position 2 of 2');
    });

    it('announces a move into a heading', async () => {
      button('issues', 'down').click();
      await flush();
      button('issues', 'indent').click();
      await flush();
      expect(draft()).toEqual(['1:intake', '2:referrals', '2:issues']);
      expect(el.querySelector('[data-testid="menu-announcement"]')!.textContent)
        .toBe('Issues moved into Intake, position 2 of 2');
    });

    describe('keyboard focus', () => {
      const active = () => document.activeElement as HTMLElement;

      it('keeps focus on the moved row: the same button, else its first enabled action', async () => {
        button('issues', 'down').focus();
        button('issues', 'down').click();
        await flush();
        // Last at the root now, so Move down is disabled: focus falls back to the row's first enabled action
        expect(button('issues', 'down').disabled).toBe(true);
        expect(active()).toBe(button('issues', 'visibility'));
        button('issues', 'indent').focus();
        button('issues', 'indent').click();
        await flush();
        expect(draft()).toEqual(['1:intake', '2:referrals', '2:issues']);
        expect(button('issues', 'indent').disabled).toBe(false);
        expect(active()).toBe(button('issues', 'indent'));
      });

      it('moves focus to the row that took a removed row\'s place', async () => {
        button('intake', 'remove').focus();
        button('intake', 'remove').click();
        await flush();
        expect(active()).toBe(button('issues', 'remove'));
      });

      it('moves focus from a tray entry just added to its neighbor in the tray', async () => {
        const tray = () => Array.from(el.querySelectorAll<HTMLElement>('[data-unplaced-key]')).map(e => e.dataset['unplacedKey']);
        const before = tray();
        const added = before[0]!;
        const addButton = el.querySelector(`[data-unplaced-key="${added}"] button`) as HTMLButtonElement;
        addButton.focus();
        addButton.click();
        await flush();
        expect(active()).toBe(el.querySelector(`[data-unplaced-key="${before[1]}"] button`));
      });
    });

    it('disables moves that are not allowed', () => {
      expect(button('issues', 'up').disabled).toBe(true);
      expect(button('issues', 'outdent').disabled).toBe(true);
      expect(button('issues', 'indent').disabled).toBe(true);
      expect(button('referrals', 'outdent').disabled).toBe(false);
      expect(button('intake', 'indent').disabled).toBe(true);
    });

    it('removing a heading sends its entities to the tray', async () => {
      button('intake', 'remove').click();
      await flush();
      expect(draft()).toEqual(['1:issues']);
      expect(el.querySelector('[data-unplaced-key="referrals"]')).toBeTruthy();
    });

    it('edits a label and icon, keeping overrides empty as null', async () => {
      const label = el.querySelector('#menu-label-issues') as HTMLInputElement;
      typeInto(label, 'Reports of issues');
      typeInto(el.querySelector('#menu-icon-issues') as HTMLInputElement, 'report');
      expect(component.rows()[0].label).toBe('Reports of issues');
      expect(component.rows()[0].icon).toBe('report');
      typeInto(label, '');
      expect(component.rows()[0].label).toBeNull();
    });

    it('toggles collapsed', () => {
      expect(el.querySelector('#menu-collapsed-issues')).toBeNull();
      (el.querySelector('#menu-collapsed-intake') as HTMLInputElement).click();
      expect(component.rows()[1].collapsed).toBe(true);
    });

    it('hides a row with the eye button, shrinking it to one line, and shows it again', async () => {
      const eye = button('issues', 'visibility');
      expect(eye.getAttribute('aria-label')).toBe('Hide Issues');
      expect(eye.textContent!.trim()).toBe('visibility');
      eye.click();
      await flush();
      expect(component.rows()[0].hidden).toBe(true);
      expect(button('issues', 'visibility').getAttribute('aria-label')).toBe('Show Issues');
      expect(button('issues', 'visibility').textContent!.trim()).toBe('visibility_off');
      expect(rowEl('issues').querySelector('#menu-label-issues')).toBeNull();
      expect(rowEl('issues').textContent).toContain('Hidden');
      expect(button('issues', 'up')).not.toBeNull();
      button('issues', 'visibility').click();
      await flush();
      expect(component.rows()[0].hidden).toBe(false);
      expect(rowEl('issues').querySelector('#menu-label-issues')).not.toBeNull();
    });

    it('saves the whole tree through the RPC body, then refreshes the sidebar menu', async () => {
      button('issues', 'down').click();
      await flush();
      saveButton().click();
      await flush();
      expect(saveTree).toHaveBeenCalledTimes(1);
      const body = saveTree.mock.calls[0][0] as MenuNodeRow[];
      expect(body.map(n => [n.node_key, n.parent_node_key, n.sort_order])).toEqual([
        ['intake', null, 0], ['referrals', 'intake', 0], ['issues', null, 10],
      ]);
      expect(saveTree.mock.calls[0][1]).toBe('v1');
      expect(refreshMenuCache).toHaveBeenCalledTimes(1);
      expect(el.textContent).toContain('Menu saved.');
      expect(saveButton().disabled).toBe(true);
    });

    it('reloads the stored tree after a save that dropped nodes whose table no longer exists', async () => {
      saveTree.mockReturnValue(of<SaveMenuResult>({ success: true, skipped: ['referrals'] }));
      button('issues', 'down').click();
      await flush();
      getNodes.mockReturnValue(snapshot(of([NODES[0], node('intake', { node_kind: 'heading', target_key: null, display_name: 'Intake', sort_order: 10 })])));
      saveButton().click();
      await flush();
      expect(getNodes).toHaveBeenCalledTimes(2);
      expect(component.rows().map(r => r.key)).toEqual(['issues', 'intake']);
      expect(component.dirty()).toBe(false);
      expect(el.textContent).toContain('Menu saved.');
    });

    it('sends the version each save returned with the next save', async () => {
      saveTree.mockReturnValue(of<SaveMenuResult>({ success: true, version: 'v2' }));
      button('issues', 'down').click();
      await flush();
      saveButton().click();
      await flush();
      button('issues', 'up').click();
      await flush();
      saveButton().click();
      await flush();
      expect(saveTree.mock.calls.map(c => c[1])).toEqual(['v1', 'v2']);
    });

    describe('when someone else saved first', () => {
      const conflictAlert = () => el.querySelector('[data-testid="menu-conflict"]') as HTMLElement | null;
      const reloadButton = () => el.querySelector('[data-testid="menu-reload"]') as HTMLButtonElement | null;

      beforeEach(async () => {
        saveTree.mockReturnValue(of<SaveMenuResult>({ success: false, conflict: true }));
        button('issues', 'down').click();
        await flush();
        saveButton().click();
        await flush();
      });

      it('keeps the draft, says why in an alert that takes focus, and offers Reload beside Discard', () => {
        expect(conflictAlert()!.getAttribute('role')).toBe('alert');
        expect(conflictAlert()!.textContent).toContain('Someone else changed the menu');
        expect(document.activeElement).toBe(conflictAlert());
        expect(discardButton().nextElementSibling).toBe(reloadButton());
        expect(component.dirty()).toBe(true);
        expect(saveButton().disabled).toBe(true);
        expect(refreshMenuCache).not.toHaveBeenCalled();
      });

      it('Reload drops the draft and loads the stored tree at its new version', async () => {
        getNodes.mockReturnValue(snapshot(of([NODES[1], NODES[2]]), 'v9'));
        saveTree.mockReturnValue(of<SaveMenuResult>({ success: true }));
        reloadButton()!.click();
        await flush();
        expect(getNodes).toHaveBeenCalledTimes(2);
        expect(draft()).toEqual(['1:intake', '2:referrals']);
        expect(component.dirty()).toBe(false);
        expect(conflictAlert()).toBeNull();
        expect(reloadButton()).toBeNull();
        (el.querySelector('[data-unplaced-key="notes"] button') as HTMLButtonElement).click();
        await flush();
        saveButton().click();
        await flush();
        expect(saveTree.mock.calls[1][1]).toBe('v9');
      });
    });

    it('shows an API error and stays dirty when saving fails', async () => {
      saveTree.mockReturnValue(of<SaveMenuResult>({ success: false, error: 'Admin access required' }));
      button('issues', 'down').click();
      await flush();
      saveButton().click();
      await flush();
      expect(el.textContent).toContain('Admin access required');
      expect(refreshMenuCache).not.toHaveBeenCalled();
      expect(component.dirty()).toBe(true);
    });

    it('blocks saving while the draft has validation errors, naming the row', async () => {
      component.newHeadingLabel.set('Group');
      component.addHeading();
      component.update('group', { label: '  ' });
      await flush();
      const issues = el.querySelector('[data-testid="menu-issues"]')!;
      expect(issues.textContent).toContain('needs a label');
      expect(saveButton().disabled).toBe(true);
      component.save();
      expect(saveTree).not.toHaveBeenCalled();
    });

    it('discards back to the loaded state', async () => {
      button('issues', 'down').click();
      await flush();
      expect(component.dirty()).toBe(true);
      discardButton().click();
      await flush();
      expect(draft()).toEqual(['1:issues', '1:intake', '2:referrals']);
      expect(component.dirty()).toBe(false);
    });

    it('applies a drag-drop reorder', async () => {
      component.onDrop({ previousIndex: 0, currentIndex: 2 } as never);
      await flush();
      expect(draft()).toEqual(['1:intake', '2:referrals', '1:issues']);
    });

    it('previews the menu being edited', async () => {
      const preview = el.querySelector('[data-testid="menu-preview"]')!;
      expect(preview.textContent).toContain('Intake');
      expect(preview.textContent).toContain('Issues');
      component.update('issues', { hidden: true });
      await flush();
      expect(preview.textContent).not.toContain('Issues');
    });
  });

  describe('dashboards', () => {
    const dashboardNode = (id: number, over: Partial<MenuNodeRow> = {}) =>
      node(`dashboard:${id}`, { node_kind: 'dashboard', target_key: null, dashboard_id: id, ...over });
    const trayKeys = () => [...el.querySelectorAll('[data-unplaced-dashboard]')].map(li => li.getAttribute('data-unplaced-dashboard'));
    const linkSelect = (key: string) => rowEl(key).querySelector('select') as HTMLSelectElement;

    it('lists the dashboards no row holds, unlisted ones included, and adds one as a root dashboard row', async () => {
      await create();
      expect(getDashboards).toHaveBeenCalledTimes(1);
      expect(trayKeys()).toEqual(['1', '2']);
      (el.querySelector('[data-unplaced-dashboard="2"] button') as HTMLButtonElement).click();
      await flush();
      expect(draft()).toEqual(['1:issues', '1:intake', '2:referrals', '1:dashboard:2']);
      expect(component.rows()[3]).toMatchObject({ kind: 'dashboard', dashboardId: 2, targetKey: null });
      expect(trayKeys()).toEqual(['1']);
      expect(rowEl('dashboard:2').textContent).toContain('Staff');
      expect(rowEl('dashboard:2').textContent).toContain('Dashboard');
      expect((el.querySelector('[data-testid="menu-announcement"]') as HTMLElement).textContent).toContain('Staff');
      // No collapsed checkbox and no dashboard select on a dashboard row
      expect(rowEl('dashboard:2').querySelector('input[type="checkbox"]')).toBeNull();
      expect(linkSelect('dashboard:2')).toBeNull();
    });

    it('saves a dashboard row with its dashboard id and no target', async () => {
      await create();
      component.addDashboard(DASHBOARDS[0]);
      await flush();
      saveButton().click();
      await flush();
      const sent = saveTree.mock.calls[0][0] as MenuNodeRow[];
      expect(sent.find(n => n.node_key === 'dashboard:1')).toMatchObject({ node_kind: 'dashboard', target_key: null, dashboard_id: 1 });
      expect(sent.find(n => n.node_key === 'intake')).toMatchObject({ dashboard_id: null });
      expect(sent.find(n => n.node_key === 'issues')).toMatchObject({ dashboard_id: null });
    });

    it('a dashboard row can go under an entity, and nothing can go under a dashboard row', async () => {
      await create({ nodes: of([node('issues', { sort_order: 0 }), dashboardNode(1, { sort_order: 10 }), node('notes', { sort_order: 20 })]) });
      expect(component.canIndent(1)).toBe(true);
      expect(component.canIndent(2)).toBe(false);
      expect(button('notes', 'indent').disabled).toBe(true);
      component.indent(1);
      await flush();
      expect(draft()).toEqual(['1:issues', '2:dashboard:1', '1:notes']);
    });

    it('links a heading to a dashboard with its select, offering only dashboards no other row holds', async () => {
      await create({ nodes: of([...NODES, dashboardNode(2, { sort_order: 20 })]) });
      const select = linkSelect('intake');
      expect([...select.options].map(o => o.value)).toEqual(['', '1']);
      select.value = '1';
      select.dispatchEvent(new Event('change'));
      await flush();
      expect(component.rows().find(r => r.key === 'intake')!.dashboardId).toBe(1);
      expect(trayKeys()).toEqual([]);
      expect(linkSelect('intake').value).toBe('1');
      // The preview's heading title opens the dashboard
      const preview = el.querySelector('[data-testid="menu-preview"]')!;
      expect(preview.querySelector('a[href="/dashboard/1"]')!.textContent).toContain('Intake');
      // Clearing the link returns the dashboard to the tray
      linkSelect('intake').value = '';
      linkSelect('intake').dispatchEvent(new Event('change'));
      await flush();
      expect(component.rows().find(r => r.key === 'intake')!.dashboardId).toBeNull();
      expect(trayKeys()).toEqual(['1']);
    });

    it('names a dashboard row by its label, else the dashboard title, and previews it as a dashboard link', async () => {
      await create({ nodes: of([dashboardNode(1), dashboardNode(2, { display_name: 'Team', sort_order: 10 })]) });
      expect(component.rowName('dashboard:1')).toBe('Overview');
      expect(component.rowName('dashboard:2')).toBe('Team');
      expect((rowEl('dashboard:1').querySelector('input[type="text"]') as HTMLInputElement).placeholder).toBe('Overview');
      const links = [...el.querySelectorAll('[data-testid="menu-preview"] a[href^="/dashboard"]')].map(a => [a.getAttribute('href'), a.textContent!.trim()]);
      expect(links).toEqual([['/dashboard/1', 'Overview'], ['/dashboard/2', 'Team']]);
    });

    it('flags, keeps and saves back a dashboard row or heading link the editor cannot see', async () => {
      await create({
        admin: false, permissions: ['metadata.menu_nodes:update'], dashboards: [DASHBOARDS[0]],
        nodes: of([node('intake', { node_kind: 'heading', target_key: null, display_name: 'Intake', dashboard_id: 2 }), dashboardNode(9, { sort_order: 10 })]),
      });
      const flagged = [...el.querySelectorAll('[data-testid="menu-not-shown"]')].map(b => b.closest('[data-row-key]')!.getAttribute('data-row-key'));
      expect(flagged).toEqual(['intake', 'dashboard:9']);
      expect(rowEl('dashboard:9').textContent).toContain('You cannot see this dashboard');
      // The unseen link stays selected; the editor's own dashboard is offered
      expect([...linkSelect('intake').options].map(o => [o.value, o.selected])).toEqual([['', false], ['2', true], ['1', false]]);
      expect(component.issues()).toEqual([]);
      // The preview leaves the unseen dashboard row out and shows the heading unlinked (it has no entries: dropped)
      expect(el.querySelector('[data-testid="menu-preview"] a[href^="/dashboard"]')).toBeNull();
      component.moveDown(0);
      await flush();
      saveButton().click();
      await flush();
      const sent = saveTree.mock.calls[0][0] as MenuNodeRow[];
      expect(sent.map(n => [n.node_key, n.dashboard_id])).toEqual([['dashboard:9', 9], ['intake', 2]]);
    });

    it('reports a dashboard row with something nested under it (stored bad data)', async () => {
      await create({ nodes: of([dashboardNode(1), node('notes', { parent_node_key: 'dashboard:1' })]) });
      expect(component.issues().map(i => i.code)).toEqual(['dashboard-children']);
      expect(el.querySelector('[data-testid="menu-issues"]')!.textContent).toContain('cannot be nested under a dashboard');
    });
  });

  describe('who sees each entry', () => {
    const NESTED: MenuNodeRow[] = [
      node('issues', { sort_order: 0 }),
      node('intake', { node_kind: 'heading', target_key: null, display_name: 'Intake', sort_order: 10, visible_to_roles: ['manager'] }),
      node('referrals', { parent_node_key: 'intake', sort_order: 0 }),
    ];
    const badge = (key: string) => rowEl(key).querySelector('[data-testid="menu-roles-badge"]');
    const panel = (key: string) => rowEl(key).querySelector('[data-testid="menu-roles-panel"]');
    const box = (key: string, role: string) => el.querySelector(`#menu-role-${key}-${role}`) as HTMLInputElement;
    const warning = (key: string) => rowEl(key).querySelector('[data-testid="menu-roles-warning"]')?.lastChild?.textContent?.trim();
    const index = (key: string) => component.rows().findIndex(r => r.key === key);
    const rolesOf = (key: string) => component.rows()[index(key)].roles;
    async function click(target: HTMLElement) {
      target.click();
      await flush();
      fixture.detectChanges();
    }

    it('says who sees each row: everyone, its own roles, or those of the heading above', async () => {
      await create({ nodes: of(NESTED) });
      expect(badge('issues')).toBeNull();
      expect(badge('intake')!.textContent).toContain('Manager');
      expect(component.visibleTo(index('issues'))).toBe('Everyone');
      expect(component.visibleTo(index('referrals'))).toBe('Manager (from Intake)');
      expect(button('intake', 'roles').getAttribute('aria-label')).toBe('Visible to: Manager, Intake');
    });

    it('limits a row to roles, marks the draft changed, and saves the keys', async () => {
      await create();
      expect(panel('issues')).toBeNull();
      await click(button('issues', 'roles'));
      expect(button('issues', 'roles').getAttribute('aria-expanded')).toBe('true');
      expect(panel('issues')!.id).toBe(button('issues', 'roles').getAttribute('aria-controls'));
      expect(box('issues', 'editor')).toBeNull();
      await click(el.querySelector('#menu-roles-only-issues') as HTMLElement);
      expect(rolesOf('issues')).toEqual([]);
      expect(component.visibleTo(0)).toBe('Admins only');
      await click(box('issues', 'manager'));
      await click(box('issues', 'editor'));
      expect(rolesOf('issues')).toEqual(['editor', 'manager']);
      expect(saveButton().disabled).toBe(false);
      await click(saveButton());
      const body = saveTree.mock.calls[0][0] as MenuNodeRow[];
      expect(body.map(n => [n.node_key, n.visible_to_roles])).toEqual([
        ['issues', ['editor', 'manager']], ['intake', null], ['referrals', null],
      ]);
    });

    it('offers no box for admin, and unticking then ticking a role leaves the draft clean', async () => {
      await create({ nodes: of(NESTED) });
      await click(button('intake', 'roles'));
      expect(box('intake', 'admin')).toBeNull();
      expect(box('intake', 'manager').checked).toBe(true);
      await click(box('intake', 'manager'));
      expect(saveButton().disabled).toBe(false);
      await click(box('intake', 'manager'));
      expect(saveButton().disabled).toBe(true);
    });

    it('clears a limit back to the heading\'s roles, and starts a new one from them', async () => {
      await create({ nodes: of(NESTED) });
      await click(button('referrals', 'roles'));
      expect(panel('referrals')!.textContent).toContain('Same as Intake');
      await click(el.querySelector('#menu-roles-only-referrals') as HTMLElement);
      expect(rolesOf('referrals')).toEqual(['manager']);
      await click(el.querySelector('#menu-roles-all-referrals') as HTMLElement);
      expect(rolesOf('referrals')).toBeNull();
    });

    it('warns when a row and the heading above share no role', async () => {
      await create({ nodes: of(NESTED) });
      expect(warning('referrals')).toBeUndefined();
      component.update('referrals', { roles: ['editor'] });
      fixture.detectChanges();
      expect(warning('referrals')).toBe('Intake shows only to Manager, so only someone who also holds one of those roles sees this.');
      component.update('referrals', { roles: ['editor', 'manager'] });
      fixture.detectChanges();
      expect(warning('referrals')).toBeUndefined();
      component.update('intake', { roles: [] });
      fixture.detectChanges();
      expect(warning('referrals')).toBe('Only admins see Intake, so only admins see this.');
    });

    it('closes the panel on Escape and returns focus to its button', async () => {
      await create();
      document.body.appendChild(el);
      await click(button('issues', 'roles'));
      panel('issues')!.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
      await flush();
      fixture.detectChanges();
      await fixture.whenStable();
      expect(panel('issues')).toBeNull();
      expect(document.activeElement).toBe(button('issues', 'roles'));
    });

    it('keeps a role this instance no longer lists', async () => {
      await create({ nodes: of([node('issues', { visible_to_roles: ['retired'] })]) });
      expect(component.visibleTo(0)).toBe('retired');
      component.toggleRole(component.rows()[0], 'editor');
      expect(rolesOf('issues')).toEqual(['editor', 'retired']);
    });

    it('previews the menu as one role sees it', async () => {
      await create({ nodes: of(NESTED) });
      const preview = () => el.querySelector('[data-testid="menu-preview"]')!.textContent!;
      const select = el.querySelector('#menu-preview-role') as HTMLSelectElement;
      const as = async (role: string) => {
        select.value = role;
        select.dispatchEvent(new Event('change'));
        await flush();
        fixture.detectChanges();
      };
      expect(preview()).toContain('Referrals');
      await as('editor');
      expect(preview()).not.toContain('Intake');
      expect(preview()).not.toContain('Referrals');
      expect(preview()).toContain('Issues');
      await as('manager');
      expect(preview()).toContain('Referrals');
      await as('admin');
      expect(preview()).toContain('Referrals');
      await as('');
      expect(preview()).toContain('Referrals');
    });

    it('previews turned-off entities only for admins', async () => {
      await create();
      component.entities.set([entity('issues', { is_enabled: false }), entity('referrals')]);
      const targets = () => JSON.stringify(component.preview());
      component.previewRole.set('editor');
      expect(targets()).not.toContain('"issues"');
      component.previewRole.set('admin');
      expect(targets()).toContain('"issues"');
    });

    it('says when the roles fail to load, keeps the tree editable and its roles, and retries', async () => {
      await create({ nodes: of(NESTED), roles: throwError(() => new Error('boom')) });
      const error = () => el.querySelector('[data-testid="menu-roles-error"]');
      expect(error()).toBeTruthy();
      expect(button('intake', 'roles').disabled).toBe(true);
      expect(draft()).toEqual(['1:issues', '1:intake', '2:referrals']);
      await click(button('issues', 'down'));
      await click(saveButton());
      const body = saveTree.mock.calls[0][0] as MenuNodeRow[];
      expect(body.find(n => n.node_key === 'intake')!.visible_to_roles).toEqual(['manager']);
      getRoles.mockReturnValue(of(ROLES));
      await click(error()!.querySelector('button') as HTMLElement);
      expect(error()).toBeNull();
      expect(button('intake', 'roles').disabled).toBe(false);
    });
  });

  it('stays saveable with a node whose target it cannot see (junction or unreadable table)', async () => {
    await create({ nodes: of([...NODES, node('consent_log', { is_hidden: true, sort_order: 30 })]) });
    const page = fixture.componentInstance;
    page.moveDown(0);
    await flush();
    expect(page.issues()).toEqual([]);
    expect(fixture.nativeElement.querySelector('[data-testid="menu-issues"]')).toBeNull();
    expect((fixture.nativeElement.querySelector('[data-testid="menu-save"]') as HTMLButtonElement).disabled).toBe(false);
    // Flagged, not blocked: the sidebar drops it for this user
    const flagged = [...fixture.nativeElement.querySelectorAll('[data-testid="menu-not-shown"]')]
      .map(b => (b as HTMLElement).closest('[data-row-key]')!.getAttribute('data-row-key'));
    expect(flagged).toEqual(['consent_log']);
  });

  it('shows a retry notice when loading fails', async () => {
    await create({ nodes: throwError(() => new Error('boom')) });
    expect(component.loadError()).toBe(true);
    expect(el.textContent).toContain('could not be loaded');
  });

  it('opens for a non-admin granted metadata.menu_nodes:update', async () => {
    await create({ admin: false, permissions: ['metadata.menu_nodes:update'] });
    expect(getNodes).toHaveBeenCalledTimes(1);
    expect(el.querySelector('[data-testid="menu-save"]')).toBeTruthy();
  });

  it('loads once the permissions arrive after the page opened (deep link)', async () => {
    const permissions: string[] = [];
    await create({ admin: false, permissions, loaded: false });
    expect(getNodes).not.toHaveBeenCalled();

    permissions.push('metadata.menu_nodes:update');
    permissionsLoaded.set(true);
    fixture.detectChanges();
    await fixture.whenStable();
    expect(getNodes).toHaveBeenCalledTimes(1);
  });

  it('shows access denied to users without the menu permission and loads nothing', async () => {
    await create({ admin: false, permissions: ['metadata.translations:update'] });
    expect(el.querySelector('[role="alert"]')!.textContent).toContain('Admin access required');
    expect(getNodes).not.toHaveBeenCalled();
    expect(el.querySelector('[data-testid="menu-save"]')).toBeNull();
  });
});
