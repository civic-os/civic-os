/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

import { HttpClient, HttpErrorResponse } from '@angular/common/http';
import { inject, Injectable } from '@angular/core';
import { Observable, catchError, map, of } from 'rxjs';
import { getPostgrestUrl } from '../config/runtime';
import { ErrorService } from './error.service';

/** A row of the `record_link_problems` view (v0.95.0): a record linking could not pair. */
export interface RecordLinkProblem {
  id: number;
  kind: 'ambiguous_account' | 'account_has_record';
  table_name: string;
  table_display_name: string | null;
  email: string;
  record_id: string | null;
  user_id: string | null;
  user_display_name: string | null;
  occurrences: number;
  created_at: string;
  last_seen_at: string;
  status: 'open' | 'dismissed' | 'resolved';
}

/** A row of the `record_link_history` view (v0.95.0): one change of a record's account. */
export interface RecordLinkHistoryEntry {
  id: number;
  table_name: string;
  table_display_name: string | null;
  record_id: string;
  from_user_id: string | null;
  from_display_name: string | null;
  to_user_id: string | null;
  to_display_name: string | null;
  source: 'sign_in' | 'record_write' | 'admin_unlink' | 'admin_move' | 'manual';
  actor_id: string | null;
  actor_display_name: string | null;
  created_at: string;
}

/**
 * Outcome of an admin link change. `messageKey` is a translation key when the
 * server named the refusal (a `HINT` key), else `message` is the humanized error.
 */
export interface RecordLinkResult {
  success: boolean;
  messageKey?: string;
  message?: string;
}

/** Refusal keys the admin RPCs send as `HINT`, each with a `record_links.error.*` translation. */
const KNOWN_HINTS = new Set([
  'record_link_table_not_linked',
  'record_link_not_linked',
  'record_link_no_account',
  'record_link_account_taken',
  'record_link_no_record',
  'record_link_problem_closed'
]);

/**
 * Admin access to record linking by verified email (v0.95.0): the open problems,
 * the change history, and unlinking or moving a linked profile extension record.
 * Every call is admin only on the server (RLS on the views, `is_admin()` in the RPCs).
 */
@Injectable({
  providedIn: 'root'
})
export class RecordLinksService {
  private http = inject(HttpClient);
  private baseUrl = getPostgrestUrl();

  getOpenProblems(): Observable<RecordLinkProblem[]> {
    return this.http.get<RecordLinkProblem[]>(
      `${this.baseUrl}record_link_problems?status=eq.open&order=last_seen_at.desc`
    );
  }

  getRecentHistory(limit = 20): Observable<RecordLinkHistoryEntry[]> {
    return this.http.get<RecordLinkHistoryEntry[]>(
      `${this.baseUrl}record_link_history?order=created_at.desc,id.desc&limit=${limit}`
    );
  }

  unlinkRecord(table: string, recordId: string | number): Observable<RecordLinkResult> {
    return this.call('unlink_profile_record', { p_table: table, p_record_id: String(recordId) });
  }

  moveRecord(table: string, recordId: string | number, userId: string): Observable<RecordLinkResult> {
    return this.call('move_profile_record', {
      p_table: table,
      p_record_id: String(recordId),
      p_user_id: userId
    });
  }

  dismissProblem(id: number): Observable<RecordLinkResult> {
    return this.call('dismiss_record_link_problem', { p_id: id });
  }

  private call(rpc: string, body: Record<string, unknown>): Observable<RecordLinkResult> {
    return this.http.post<void>(`${this.baseUrl}rpc/${rpc}`, body).pipe(
      map((): RecordLinkResult => ({ success: true })),
      catchError((error: HttpErrorResponse) => of(RecordLinksService.toResult(error)))
    );
  }

  /** Maps a refusal to a translation key when the server named it, else to a humanized message. */
  static toResult(error: HttpErrorResponse): RecordLinkResult {
    const body = error.error ?? {};
    if (typeof body.hint === 'string' && KNOWN_HINTS.has(body.hint)) {
      return { success: false, messageKey: `record_links.error.${body.hint}` };
    }
    return {
      success: false,
      message: ErrorService.parseToHuman({
        ...body,
        httpCode: error.status,
        message: body.message ?? error.message,
        humanMessage: ''
      })
    };
  }
}
