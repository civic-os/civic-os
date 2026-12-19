/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

import { TestBed } from '@angular/core/testing';
import { provideZonelessChangeDetection } from '@angular/core';
import { HttpErrorResponse, provideHttpClient, withXhr } from '@angular/common/http';
import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';
import { firstValueFrom } from 'rxjs';
import { RecordLinksService } from './record-links.service';
import { getPostgrestUrl } from '../config/runtime';

describe('RecordLinksService', () => {
    let service: RecordLinksService;
    let httpMock: HttpTestingController;
    const base = getPostgrestUrl();

    beforeEach(() => {
        TestBed.configureTestingModule({
            providers: [
                provideZonelessChangeDetection(),
                provideHttpClient(withXhr()),
                provideHttpClientTesting()
            ]
        });
        service = TestBed.inject(RecordLinksService);
        httpMock = TestBed.inject(HttpTestingController);
    });

    afterEach(() => httpMock.verify());

    it('reads the open problems, newest first', async () => {
        const result = firstValueFrom(service.getOpenProblems());
        const req = httpMock.expectOne(`${base}record_link_problems?status=eq.open&order=last_seen_at.desc`);
        expect(req.request.method).toBe('GET');
        req.flush([{ id: 1 }]);
        expect(await result).toEqual([{ id: 1 }]);
    });

    it('reads the latest link changes with a limit', async () => {
        const result = firstValueFrom(service.getRecentHistory(5));
        httpMock.expectOne(`${base}record_link_history?order=created_at.desc,id.desc&limit=5`).flush([]);
        expect(await result).toEqual([]);
    });

    it('unlinks a record, sending its id as text', async () => {
        const result = firstValueFrom(service.unlinkRecord('clients', 42));
        const req = httpMock.expectOne(`${base}rpc/unlink_profile_record`);
        expect(req.request.method).toBe('POST');
        expect(req.request.body).toEqual({ p_table: 'clients', p_record_id: '42' });
        req.flush(null);
        expect(await result).toEqual({ success: true });
    });

    it('moves a record to another account', async () => {
        const result = firstValueFrom(service.moveRecord('clients', '7', 'user-2'));
        const req = httpMock.expectOne(`${base}rpc/move_profile_record`);
        expect(req.request.body).toEqual({ p_table: 'clients', p_record_id: '7', p_user_id: 'user-2' });
        req.flush(null);
        expect(await result).toEqual({ success: true });
    });

    it('dismisses a problem', async () => {
        const result = firstValueFrom(service.dismissProblem(3));
        const req = httpMock.expectOne(`${base}rpc/dismiss_record_link_problem`);
        expect(req.request.body).toEqual({ p_id: 3 });
        req.flush(null);
        expect(await result).toEqual({ success: true });
    });

    it('maps a named refusal to its translation key', async () => {
        const result = firstValueFrom(service.moveRecord('clients', '7', 'user-2'));
        httpMock.expectOne(`${base}rpc/move_profile_record`).flush(
            { code: '22023', message: 'account already has a record', hint: 'record_link_account_taken' },
            { status: 400, statusText: 'Bad Request' }
        );
        expect(await result).toEqual({
            success: false,
            messageKey: 'record_links.error.record_link_account_taken'
        });
    });

    it('humanizes any other error', () => {
        const error = new HttpErrorResponse({
            status: 403,
            error: { code: '42501', message: 'permission denied', hint: 'something_else' }
        });
        const result = RecordLinksService.toResult(error);
        expect(result.success).toBe(false);
        expect(result.messageKey).toBeUndefined();
        expect(result.message).toEqual(expect.any(String));
        expect(result.message!.length).toBeGreaterThan(0);
    });

    it('humanizes an error with no body', () => {
        const result = RecordLinksService.toResult(new HttpErrorResponse({ status: 0, error: null }));
        expect(result.success).toBe(false);
        expect(result.message).toEqual(expect.any(String));
    });
});
