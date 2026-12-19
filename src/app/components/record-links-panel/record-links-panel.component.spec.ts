/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

import { TestBed } from '@angular/core/testing';
import { provideZonelessChangeDetection, signal } from '@angular/core';
import { provideRouter } from '@angular/router';
import { of, throwError } from 'rxjs';
import { RecordLinksPanelComponent } from './record-links-panel.component';
import {
    RecordLinkHistoryEntry,
    RecordLinkProblem,
    RecordLinksService
} from '../../services/record-links.service';
import { TranslationService } from '../../services/translation.service';
import { EN_TRANSLATIONS } from '../../i18n/en.translations';

describe('RecordLinksPanelComponent', () => {
    let recordLinks: any;

    const problem = (overrides: Partial<RecordLinkProblem> = {}): RecordLinkProblem => ({
        id: 1,
        kind: 'ambiguous_account',
        table_name: 'clients',
        table_display_name: 'Clients',
        email: 'amina@example.test',
        record_id: '12',
        user_id: null,
        user_display_name: null,
        occurrences: 2,
        created_at: '2026-12-01T10:00:00Z',
        last_seen_at: '2026-12-02T10:00:00Z',
        status: 'open',
        ...overrides
    });

    const change: RecordLinkHistoryEntry = {
        id: 5,
        table_name: 'clients',
        table_display_name: 'Clients',
        record_id: '12',
        from_user_id: null,
        from_display_name: null,
        to_user_id: 'user-1',
        to_display_name: 'Amina H.',
        source: 'sign_in',
        actor_id: null,
        actor_display_name: null,
        created_at: '2026-12-02T10:00:00Z'
    };

    // Like the real service: bundled English with {{param}} interpolation, else the key.
    const translate = (key: string, params?: Record<string, string | number>) =>
        Object.entries(params ?? {}).reduce(
            (text, [name, value]) => text.replaceAll(`{{${name}}}`, String(value)),
            EN_TRANSLATIONS[key] ?? key
        );

    function create() {
        const fixture = TestBed.createComponent(RecordLinksPanelComponent);
        fixture.detectChanges();
        return fixture;
    }

    beforeEach(() => {
        recordLinks = {
            getOpenProblems: vi.fn().mockReturnValue(of([problem()])),
            getRecentHistory: vi.fn().mockReturnValue(of([change])),
            dismissProblem: vi.fn().mockReturnValue(of({ success: true }))
        };
        TestBed.configureTestingModule({
            imports: [RecordLinksPanelComponent],
            providers: [
                provideZonelessChangeDetection(),
                provideRouter([]),
                { provide: RecordLinksService, useValue: recordLinks },
                {
                    provide: TranslationService,
                    useValue: { version: signal(1), loading: signal(false), get: translate }
                }
            ]
        });
    });

    it('lists the open problems and the latest changes', () => {
        const fixture = create();
        const text: string = fixture.nativeElement.textContent;
        expect(text).toContain(EN_TRANSLATIONS['record_links.kind.ambiguous_account']);
        expect(text).toContain('amina@example.test');
        expect(text).toContain('Amina H.');
        expect(text).toContain(EN_TRANSLATIONS['record_links.source.sign_in']);
        const recordLink: HTMLAnchorElement = fixture.nativeElement.querySelector('a[href="/view/clients/12"]');
        expect(recordLink).toBeTruthy();
    });

    it('says when nothing needs attention', () => {
        recordLinks.getOpenProblems.mockReturnValue(of([]));
        recordLinks.getRecentHistory.mockReturnValue(of([]));
        const text: string = create().nativeElement.textContent;
        expect(text).toContain(EN_TRANSLATIONS['record_links.no_problems']);
        expect(text).toContain(EN_TRANSLATIONS['record_links.no_history']);
    });

    it('shows a load failure', () => {
        recordLinks.getOpenProblems.mockReturnValue(throwError(() => new Error('403')));
        const fixture = create();
        expect(fixture.componentInstance.loadFailed()).toBe(true);
        expect(fixture.nativeElement.textContent).toContain(EN_TRANSLATIONS['record_links.load_failed']);
    });

    it('names the problem on its dismiss button', () => {
        const button: HTMLButtonElement = create().nativeElement.querySelector('button[aria-label^="Dismiss"]');
        expect(button.getAttribute('aria-label')).toBe('Dismiss the problem for amina@example.test');
    });

    it('removes a dismissed problem and announces it', () => {
        const fixture = create();
        fixture.componentInstance.dismiss(problem());
        fixture.detectChanges();
        expect(recordLinks.dismissProblem).toHaveBeenCalledWith(1);
        expect(fixture.componentInstance.problems()).toEqual([]);
        expect(fixture.componentInstance.statusMessage()).toBe('Problem for amina@example.test dismissed');
        expect(fixture.componentInstance.dismissing()).toBeNull();
    });

    it('shows a named refusal in the reader\'s language and keeps the problem', () => {
        recordLinks.dismissProblem.mockReturnValue(of({
            success: false,
            messageKey: 'record_links.error.record_link_problem_closed'
        }));
        const fixture = create();
        fixture.componentInstance.dismiss(problem());
        fixture.detectChanges();
        expect(fixture.componentInstance.problems().length).toBe(1);
        const alert: HTMLElement = fixture.nativeElement.querySelector('[role="alert"]');
        expect(alert.textContent).toContain(EN_TRANSLATIONS['record_links.error.record_link_problem_closed']);
    });

    it('shows any other refusal as the server explained it', () => {
        recordLinks.dismissProblem.mockReturnValue(of({ success: false, message: 'Permission denied' }));
        const fixture = create();
        fixture.componentInstance.dismiss(problem());
        expect(fixture.componentInstance.errorMessage()).toBe('Permission denied');
    });

    it('reloads both lists on refresh', () => {
        const fixture = create();
        fixture.componentInstance.load();
        expect(recordLinks.getOpenProblems).toHaveBeenCalledTimes(2);
        expect(recordLinks.getRecentHistory).toHaveBeenCalledTimes(2);
    });
});
