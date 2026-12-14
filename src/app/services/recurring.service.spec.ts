/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU Affero General Public License as published
 * by the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

import { TestBed } from '@angular/core/testing';
import { provideHttpClient, withXhr } from '@angular/common/http';
import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';
import { provideZonelessChangeDetection } from '@angular/core';
import { RecurringService } from './recurring.service';
import { RRuleConfig } from '../interfaces/entity';
import { firstValueFrom } from 'rxjs';
import { settle } from '../testing/await-http';

describe('RecurringService', () => {
    let service: RecurringService;
    let httpMock: HttpTestingController;

    beforeEach(() => {
        TestBed.configureTestingModule({
            providers: [
                provideZonelessChangeDetection(),
                provideHttpClient(withXhr()),
                provideHttpClientTesting(),
                RecurringService
            ]
        });
        service = TestBed.inject(RecurringService);
        httpMock = TestBed.inject(HttpTestingController);
        (window as any).civicOsConfig = { postgrestUrl: 'http://test/' };
    });

    afterEach(() => {
        httpMock.verify();
        delete (window as any).civicOsConfig;
    });

    it('should be created', () => {
        expect(service).toBeTruthy();
    });

    // ============================================================================
    // buildRRuleString Tests
    // ============================================================================

    describe('buildRRuleString', () => {
        it('should build basic daily rule', () => {
            const config: RRuleConfig = {
                frequency: 'DAILY',
                interval: 1
            };
            expect(service.buildRRuleString(config)).toBe('FREQ=DAILY');
        });

        it('should build daily rule with interval', () => {
            const config: RRuleConfig = {
                frequency: 'DAILY',
                interval: 3
            };
            expect(service.buildRRuleString(config)).toBe('FREQ=DAILY;INTERVAL=3');
        });

        it('should build weekly rule with days', () => {
            const config: RRuleConfig = {
                frequency: 'WEEKLY',
                interval: 1,
                byDay: ['MO', 'WE', 'FR']
            };
            expect(service.buildRRuleString(config)).toBe('FREQ=WEEKLY;BYDAY=MO,WE,FR');
        });

        it('should build weekly rule with interval and days', () => {
            const config: RRuleConfig = {
                frequency: 'WEEKLY',
                interval: 2,
                byDay: ['TU', 'TH']
            };
            expect(service.buildRRuleString(config)).toBe('FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,TH');
        });

        it('should build monthly rule with day of month (BYMONTHDAY)', () => {
            const config: RRuleConfig = {
                frequency: 'MONTHLY',
                interval: 1,
                byMonthDay: [15]
            };
            expect(service.buildRRuleString(config)).toBe('FREQ=MONTHLY;BYMONTHDAY=15');
        });

        it('should build monthly rule with Nth weekday (BYSETPOS)', () => {
            // "2nd Tuesday of every month"
            const config: RRuleConfig = {
                frequency: 'MONTHLY',
                interval: 1,
                byDay: ['TU'],
                bySetPos: [2]
            };
            expect(service.buildRRuleString(config)).toBe('FREQ=MONTHLY;BYDAY=TU;BYSETPOS=2');
        });

        it('should build monthly rule with last Friday (BYSETPOS=-1)', () => {
            // "Last Friday of every month"
            const config: RRuleConfig = {
                frequency: 'MONTHLY',
                interval: 1,
                byDay: ['FR'],
                bySetPos: [-1]
            };
            expect(service.buildRRuleString(config)).toBe('FREQ=MONTHLY;BYDAY=FR;BYSETPOS=-1');
        });

        it('should build yearly rule', () => {
            const config: RRuleConfig = {
                frequency: 'YEARLY',
                interval: 1
            };
            expect(service.buildRRuleString(config)).toBe('FREQ=YEARLY');
        });

        it('should include COUNT end condition', () => {
            const config: RRuleConfig = {
                frequency: 'WEEKLY',
                interval: 1,
                byDay: ['MO'],
                count: 10
            };
            expect(service.buildRRuleString(config)).toBe('FREQ=WEEKLY;BYDAY=MO;COUNT=10');
        });

        it('should include UNTIL end condition', () => {
            const config: RRuleConfig = {
                frequency: 'DAILY',
                interval: 1,
                until: '2025-12-31'
            };
            // The end of that day in the series' own time, no Z, so Dec 31 is included
            expect(service.buildRRuleString(config)).toBe('FREQ=DAILY;UNTIL=20251231T235959');
        });

        it('should reject an end date that is not YYYY-MM-DD', () => {
            expect(() => service.buildRRuleString({ frequency: 'DAILY', interval: 1, until: '12/31/2025' }))
                .toThrowError(/YYYY-MM-DD/);
        });

        it('should not include INTERVAL=1', () => {
            const config: RRuleConfig = {
                frequency: 'DAILY',
                interval: 1
            };
            expect(service.buildRRuleString(config)).not.toContain('INTERVAL');
        });
    });

    // ============================================================================
    // parseRRuleString Tests
    // ============================================================================

    describe('parseRRuleString', () => {
        it('should parse basic daily rule', () => {
            const result = service.parseRRuleString('FREQ=DAILY');
            expect(result.frequency).toBe('DAILY');
            expect(result.interval).toBe(1); // Default
        });

        it('should parse weekly rule with days', () => {
            const result = service.parseRRuleString('FREQ=WEEKLY;BYDAY=MO,WE,FR');
            expect(result.frequency).toBe('WEEKLY');
            expect(result.byDay).toEqual(['MO', 'WE', 'FR']);
        });

        it('should parse monthly rule with BYMONTHDAY', () => {
            const result = service.parseRRuleString('FREQ=MONTHLY;BYMONTHDAY=15');
            expect(result.frequency).toBe('MONTHLY');
            expect(result.byMonthDay).toEqual([15]);
        });

        it('should parse monthly rule with BYSETPOS (2nd Tuesday)', () => {
            const result = service.parseRRuleString('FREQ=MONTHLY;BYDAY=TU;BYSETPOS=2');
            expect(result.frequency).toBe('MONTHLY');
            expect(result.byDay).toEqual(['TU']);
            expect(result.bySetPos).toEqual([2]);
        });

        it('should parse monthly rule with BYSETPOS (last Friday)', () => {
            const result = service.parseRRuleString('FREQ=MONTHLY;BYDAY=FR;BYSETPOS=-1');
            expect(result.frequency).toBe('MONTHLY');
            expect(result.byDay).toEqual(['FR']);
            expect(result.bySetPos).toEqual([-1]);
        });

        it('should parse with INTERVAL', () => {
            const result = service.parseRRuleString('FREQ=WEEKLY;INTERVAL=2;BYDAY=MO');
            expect(result.interval).toBe(2);
        });

        it('should parse with COUNT', () => {
            const result = service.parseRRuleString('FREQ=DAILY;COUNT=10');
            expect(result.count).toBe(10);
        });

        it('should parse with UNTIL', () => {
            const result = service.parseRRuleString('FREQ=DAILY;UNTIL=20251231T000000Z');
            expect(result.until).toBe('2025-12-31');
        });

        it('should parse a local UNTIL (no Z)', () => {
            expect(service.parseRRuleString('FREQ=DAILY;UNTIL=20251231T235959').until).toBe('2025-12-31');
        });

        it('should round-trip an end date through the local UNTIL', () => {
            const rrule = service.buildRRuleString({ frequency: 'WEEKLY', interval: 1, byDay: ['TU'], until: '2027-04-20' });
            expect(service.parseRRuleString(rrule).until).toBe('2027-04-20');
        });

        it('should handle roundtrip (build then parse)', () => {
            const original: RRuleConfig = {
                frequency: 'WEEKLY',
                interval: 2,
                byDay: ['MO', 'WE', 'FR'],
                count: 10
            };
            const built = service.buildRRuleString(original);
            const parsed = service.parseRRuleString(built);

            expect(parsed.frequency).toBe(original.frequency);
            expect(parsed.interval).toBe(original.interval);
            expect(parsed.byDay).toEqual(original.byDay);
            expect(parsed.count).toBe(original.count);
        });
    });

    // ============================================================================
    // describeRRule Tests
    // ============================================================================

    describe('describeRRule', () => {
        it('should describe basic daily rule', () => {
            expect(service.describeRRule('FREQ=DAILY')).toBe('Every day');
        });

        it('should describe daily with interval', () => {
            expect(service.describeRRule('FREQ=DAILY;INTERVAL=3')).toBe('Every 3 days');
        });

        it('should describe weekly rule with days', () => {
            const result = service.describeRRule('FREQ=WEEKLY;BYDAY=MO,WE,FR');
            expect(result).toBe('Weekly on Monday, Wednesday, Friday');
        });

        it('should describe bi-weekly rule with days', () => {
            const result = service.describeRRule('FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,TH');
            expect(result).toBe('Every 2 weeks on Tuesday, Thursday');
        });

        it('should describe monthly with day of month', () => {
            expect(service.describeRRule('FREQ=MONTHLY;BYMONTHDAY=15'))
                .toBe('Monthly on day 15');
        });

        it('should describe monthly with BYSETPOS (2nd Tuesday)', () => {
            const result = service.describeRRule('FREQ=MONTHLY;BYDAY=TU;BYSETPOS=2');
            expect(result).toBe('Monthly on the 2nd Tuesday');
        });

        it('should describe monthly with BYSETPOS (last Friday)', () => {
            const result = service.describeRRule('FREQ=MONTHLY;BYDAY=FR;BYSETPOS=-1');
            expect(result).toBe('Monthly on the last Friday');
        });

        it('should describe yearly rule', () => {
            expect(service.describeRRule('FREQ=YEARLY')).toBe('Every year');
        });

        it('should include count in description', () => {
            const result = service.describeRRule('FREQ=DAILY;COUNT=10');
            expect(result).toBe('Every day, 10 times');
        });

        it('should include until date in description', () => {
            const result = service.describeRRule('FREQ=WEEKLY;BYDAY=MO;UNTIL=20251231T000000Z');
            expect(result).toContain('Weekly on Monday, until');
        });

        // A local-constructor Date is Dec 31 in every browser zone; reading "2025-12-31"
        // as an instant made it Dec 30 west of UTC.
        it.each([
            'FREQ=WEEKLY;BYDAY=MO;UNTIL=20251231T235959',
            'FREQ=WEEKLY;BYDAY=MO;UNTIL=20251231T000000Z',
        ])('should name the UNTIL calendar date in any browser zone (%s)', (rrule) => {
            expect(service.describeRRule(rrule))
                .toBe(`Weekly on Monday, until ${new Date(2025, 11, 31).toLocaleDateString()}`);
        });
    });

    // ============================================================================
    // Edge Cases
    // ============================================================================

    describe('edge cases', () => {
        it('should handle empty BYDAY gracefully', () => {
            const config: RRuleConfig = {
                frequency: 'WEEKLY',
                interval: 1,
                byDay: []
            };
            const result = service.buildRRuleString(config);
            expect(result).toBe('FREQ=WEEKLY');
            expect(result).not.toContain('BYDAY');
        });

        it('should handle multiple BYMONTHDAY values', () => {
            const config: RRuleConfig = {
                frequency: 'MONTHLY',
                interval: 1,
                byMonthDay: [1, 15]
            };
            expect(service.buildRRuleString(config)).toBe('FREQ=MONTHLY;BYMONTHDAY=1,15');
        });

        it('should handle BYMONTH for yearly rules', () => {
            const config: RRuleConfig = {
                frequency: 'YEARLY',
                interval: 1,
                byMonth: [3, 6, 9, 12]
            };
            expect(service.buildRRuleString(config)).toContain('BYMONTH=3,6,9,12');
        });

        it('should return partial config for invalid RRULE', () => {
            // Service should gracefully handle partial/invalid RRULEs
            const result = service.parseRRuleString('FREQ=WEEKLY');
            expect(result.frequency).toBe('WEEKLY');
            expect(result.interval).toBe(1); // Default
            expect(result.byDay).toBeUndefined();
        });
    });

    // ============================================================================
    // HTTP Method Tests
    // ============================================================================

    describe('HTTP Methods', () => {
        it('should POST to rpc/get_series_membership', async () => {
            const result$ = firstValueFrom(service.getSeriesMembership('reservations', 42));

            const req = httpMock.expectOne('http://test/rpc/get_series_membership');
            expect(req.request.method).toBe('POST');
            expect(req.request.body).toEqual({
                p_entity_table: 'reservations',
                p_entity_id: 42
            });
            req.flush({ is_member: true, series_id: 1, group_id: 1 });
            const result = await result$;
            expect(result.is_member).toBe(true);
        });

        it('should POST to rpc/create_recurring_series', async () => {
            const params = {
                groupName: 'Test Series',
                entityTable: 'reservations',
                entityTemplate: { room_id: 5 },
                rrule: 'FREQ=WEEKLY;BYDAY=MO;COUNT=10',
                dtstart: '2026-04-28T17:00',
                duration: 'PT1H',
                timezone: 'America/New_York'
            };

            const result$ = firstValueFrom(service.createSeries(params));

            const req = httpMock.expectOne('http://test/rpc/create_recurring_series');
            expect(req.request.method).toBe('POST');
            expect(req.request.body.p_group_name).toBe('Test Series');
            expect(req.request.body.p_dtstart).toBe('2026-04-28T17:00');
            expect(req.request.body.p_rrule).toBe('FREQ=WEEKLY;BYDAY=MO;COUNT=10');
            expect(req.request.body.p_entity_template).toEqual({ room_id: 5 });
            req.flush({ success: true, group_id: 1, series_id: 1, message: 'Created' });
            await result$;

        });

        it('should GET schema_series_groups with order', async () => {
            const result$ = firstValueFrom(service.getSeriesGroups());

            const req = httpMock.expectOne('http://test/schema_series_groups?order=updated_at.desc');
            expect(req.request.method).toBe('GET');
            req.flush([]);
            await result$;

        });

        it('should POST the template and half-open ranges to the named conflict check', async () => {
            const result$ = firstValueFrom(service.checkSeriesConflicts(
                'check_room_conflicts',
                { resource_id: 5, purpose: 'Yoga' },
                [{ start: '2026-01-01T10:00:00.000Z', end: '2026-01-01T11:00:00.000Z' }]
            ));

            const req = httpMock.expectOne('http://test/rpc/check_room_conflicts');
            expect(req.request.method).toBe('POST');
            expect(req.request.body).toEqual({
                p_template: { resource_id: 5, purpose: 'Yoga' },
                p_occurrences: ['[2026-01-01T10:00:00.000Z,2026-01-01T11:00:00.000Z)']
            });
            const rows = [{ occurrence_index: 1, display_name: 'Request #3', entity_type: 'reservation_requests', entity_id: '3' }];
            req.flush(rows);
            expect(await result$).toEqual(rows);
        });

        it('should pass a failed conflict check on to the caller', async () => {
            const result$ = firstValueFrom(service.checkSeriesConflicts('check_room_conflicts', {}, []));

            httpMock.expectOne('http://test/rpc/check_room_conflicts')
                .flush({ message: 'boom' }, { status: 500, statusText: 'Server Error' });
            await expect(result$).rejects.toMatchObject({ status: 500 });
        });

        it('should POST to rpc/update_series_schedule', async () => {
            const result$ = firstValueFrom(service.updateSeriesSchedule(1, '2026-04-28T17:00', 'PT2H', 'FREQ=WEEKLY;BYDAY=TU'));

            const req = httpMock.expectOne('http://test/rpc/update_series_schedule');
            expect(req.request.method).toBe('POST');
            expect(req.request.body.p_series_id).toBe(1);
            expect(req.request.body.p_dtstart).toBe('2026-04-28T17:00');
            expect(req.request.body.p_duration).toBe('PT2H');
            expect(req.request.body.p_rrule).toBe('FREQ=WEEKLY;BYDAY=TU');
            req.flush({ success: true });
            await result$;

        });

        it('should POST to rpc/delete_series_with_instances', async () => {
            const result$ = firstValueFrom(service.deleteSeries(42));

            const req = httpMock.expectOne('http://test/rpc/delete_series_with_instances');
            expect(req.request.method).toBe('POST');
            expect(req.request.body).toEqual({ p_series_id: 42 });
            req.flush({ success: true });
            await result$;

        });

        it('should POST to rpc/reschedule_occurrence', async () => {
            const result$ = firstValueFrom(service.rescheduleOccurrence('reservations', 10, '[2026-01-15T14:00:00Z,2026-01-15T16:00:00Z)'));

            const req = httpMock.expectOne('http://test/rpc/reschedule_occurrence');
            expect(req.request.method).toBe('POST');
            expect(req.request.body.p_entity_table).toBe('reservations');
            expect(req.request.body.p_entity_id).toBe(10);
            expect(req.request.body.p_new_time_slot).toBe('[2026-01-15T14:00:00Z,2026-01-15T16:00:00Z)');
            req.flush({ success: true });
            await result$;

        });

        it('should POST to rpc/cancel_series_occurrence', async () => {
            const result$ = firstValueFrom(service.cancelOccurrence('reservations', 10, 'Holiday'));

            const req = httpMock.expectOne('http://test/rpc/cancel_series_occurrence');
            expect(req.request.method).toBe('POST');
            expect(req.request.body.p_entity_table).toBe('reservations');
            expect(req.request.body.p_entity_id).toBe(10);
            expect(req.request.body.p_reason).toBe('Holiday');
            req.flush({ success: true });
            await result$;

        });
    });
    describe('getSeriesSchedule', () => {
        it('reads the series wall-clock dtstart, timezone and time slot column', async () => {
            let result: any;
            service.getSeriesSchedule(3).subscribe(r => result = r);

            const req = httpMock.expectOne('http://test/time_slot_series?id=eq.3&select=timezone,dtstart,time_slot_property');
            expect(req.request.method).toBe('GET');
            req.flush([{ timezone: 'America/New_York', dtstart: '2026-01-06T17:30:00', time_slot_property: 'time_slot' }]);
            await settle();

            expect(result).toEqual({ timezone: 'America/New_York', dtstart: '2026-01-06T17:30:00', time_slot_property: 'time_slot' });
        });

        it('returns null when the series is not found or the request fails', async () => {
            const results: any[] = [];
            service.getSeriesSchedule(4).subscribe(r => results.push(r));
            httpMock.expectOne('http://test/time_slot_series?id=eq.4&select=timezone,dtstart,time_slot_property').flush([]);
            await settle();
            service.getSeriesSchedule(5).subscribe(r => results.push(r));
            httpMock.expectOne('http://test/time_slot_series?id=eq.5&select=timezone,dtstart,time_slot_property')
                .flush({ message: 'boom' }, { status: 500, statusText: 'Server Error' });
            await settle();

            expect(results).toEqual([null, null]);
        });
    });
    describe('getSeriesInstances date filters', () => {
        afterEach(() => vi.useRealTimers());

        it('filters upcoming/past by today in the series timezone, not the UTC or browser date', () => {
            // 04:30 UTC on Dec 8 is still Dec 7 in New York
            vi.useFakeTimers({ toFake: ['Date'] });
            vi.setSystemTime(new Date('2026-12-08T04:30:00.000Z'));

            service.getSeriesInstances(2, 'upcoming', 'America/New_York').subscribe();
            service.getSeriesInstances(2, 'past', 'America/New_York').subscribe();
            service.getSeriesInstances(2, 'upcoming').subscribe();

            const urls = httpMock.match(() => true).map(r => r.request.urlWithParams);
            expect(urls[0]).toContain('&occurrence_date=gte.2026-12-07&');
            expect(urls[1]).toContain('&occurrence_date=lt.2026-12-07&');
            // No series timezone: UTC, the worker's rule
            expect(urls[2]).toContain('&occurrence_date=gte.2026-12-08&');
        });
    });
    describe('template key removal (#219)', () => {
        it('sends p_remove_keys to update_series_template only when there are keys to remove', () => {
            service.updateSeriesTemplate(53, { purpose: 'Yoga' }).subscribe();
            service.updateSeriesTemplate(53, { purpose: 'Yoga' }, true, ['notes']).subscribe();
            const [plain, removing] = httpMock.match(r => r.url === 'http://test/rpc/update_series_template');
            expect(plain.request.body).toEqual({ p_series_id: 53, p_new_template: { purpose: 'Yoga' }, p_skip_exceptions: true });
            expect(removing.request.body).toEqual({
                p_series_id: 53, p_new_template: { purpose: 'Yoga' }, p_skip_exceptions: true, p_remove_keys: ['notes']
            });
            plain.flush({ success: true });
            removing.flush({ success: true });
        });

        it('sends p_remove_keys to split_series_from_date only when there are keys to remove', () => {
            const base = { seriesId: 53, splitDate: '2027-04-07', newDtstart: '2027-04-07T18:00:00', newTemplate: { purpose: 'Yoga' } };
            service.splitSeries({ ...base, removeKeys: [] }).subscribe();
            service.splitSeries({ ...base, removeKeys: ['notes'] }).subscribe();
            const [plain, removing] = httpMock.match(r => r.url === 'http://test/rpc/split_series_from_date');
            expect(plain.request.body).not.toHaveProperty('p_remove_keys');
            expect(removing.request.body.p_remove_keys).toEqual(['notes']);
            plain.flush({ success: true });
            removing.flush({ success: true });
        });
    });
});
