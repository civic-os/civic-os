/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

import { ChangeDetectionStrategy, Component, DestroyRef, inject, signal } from '@angular/core';
import { DatePipe } from '@angular/common';
import { RouterLink } from '@angular/router';
import { forkJoin } from 'rxjs';
import { takeUntilDestroyed } from '@angular/core/rxjs-interop';
import { TranslatePipe } from '../../pipes/translate.pipe';
import { TranslationService } from '../../services/translation.service';
import {
  RecordLinkHistoryEntry,
  RecordLinkProblem,
  RecordLinksService
} from '../../services/record-links.service';

/**
 * Record linking by verified email, for admins on User Management (v0.95.0):
 * the records linking could not pair (open problems, which an admin dismisses
 * once handled) and the latest changes of a record's account.
 */
@Component({
  selector: 'app-record-links-panel',
  imports: [DatePipe, RouterLink, TranslatePipe],
  changeDetection: ChangeDetectionStrategy.OnPush,
  templateUrl: './record-links-panel.component.html'
})
export class RecordLinksPanelComponent {
  private recordLinks = inject(RecordLinksService);
  private translation = inject(TranslationService);
  private destroyRef = inject(DestroyRef);

  problems = signal<RecordLinkProblem[]>([]);
  history = signal<RecordLinkHistoryEntry[]>([]);
  loading = signal(true);
  loadFailed = signal(false);
  /** Id of the problem being dismissed, so its button is disabled meanwhile. */
  dismissing = signal<number | null>(null);
  errorMessage = signal<string | undefined>(undefined);
  /** Polite status for screen readers after a dismissal. */
  statusMessage = signal('');

  constructor() {
    this.load();
  }

  load(): void {
    this.loading.set(true);
    this.loadFailed.set(false);
    forkJoin({
      problems: this.recordLinks.getOpenProblems(),
      history: this.recordLinks.getRecentHistory()
    })
      .pipe(takeUntilDestroyed(this.destroyRef))
      .subscribe({
        next: ({ problems, history }) => {
          this.problems.set(problems);
          this.history.set(history);
          this.loading.set(false);
        },
        error: () => {
          this.loadFailed.set(true);
          this.loading.set(false);
        }
      });
  }

  dismiss(problem: RecordLinkProblem): void {
    this.dismissing.set(problem.id);
    this.errorMessage.set(undefined);
    this.recordLinks
      .dismissProblem(problem.id)
      .pipe(takeUntilDestroyed(this.destroyRef))
      .subscribe(result => {
        this.dismissing.set(null);
        if (result.success) {
          this.problems.update(list => list.filter(p => p.id !== problem.id));
          this.statusMessage.set(this.translation.get('record_links.dismissed', { email: problem.email }));
        } else {
          this.errorMessage.set(
            result.messageKey ? this.translation.get(result.messageKey) : result.message
          );
        }
      });
  }

  problemKindKey(kind: RecordLinkProblem['kind']): string {
    return `record_links.kind.${kind}`;
  }

  sourceKey(source: RecordLinkHistoryEntry['source']): string {
    return `record_links.source.${source}`;
  }
}
